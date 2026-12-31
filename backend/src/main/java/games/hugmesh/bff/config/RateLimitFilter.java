package games.hugmesh.bff.config;

import games.hugmesh.bff.security.Roles;
import games.hugmesh.bff.service.DistributedRateLimitService;
import games.hugmesh.bff.service.RevocationListService;
import io.github.resilience4j.circuitbreaker.CircuitBreaker;
import io.github.resilience4j.circuitbreaker.CircuitBreakerRegistry;
import io.github.resilience4j.reactor.circuitbreaker.operator.CircuitBreakerOperator;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.core.Ordered;
import org.springframework.core.annotation.Order;
import org.springframework.http.HttpStatus;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.stereotype.Component;
import org.springframework.web.server.ServerWebExchange;
import org.springframework.web.server.WebFilter;
import org.springframework.web.server.WebFilterChain;
import reactor.core.publisher.Mono;

import java.net.InetSocketAddress;
import java.time.Duration;
import java.time.Instant;
import java.util.Arrays;
import java.util.List;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Token-bucket rate limiter on credential-grant endpoints.
 *
 * <p>OWASP: Authentication endpoints are the canonical place
 * credential-stuffing / brute-force attempts land. We cap each
 * remote-IP at {@link #MAX_PER_WINDOW} requests per
 * {@link #WINDOW} on {@code /api/auth/token} (and
 * {@code /api/admin/actions/*} so a stolen ROLE_ADMIN token can't
 * fan out arbitrary bans). Other endpoints stay un-throttled at this
 * layer; nginx applies a wider per-IP req-per-second limit at the
 * edge.
 *
 * <p>Two-layer storage:
 * <ol>
 *   <li><b>In-process bucket</b> (this class) — per-pod fast-fail.
 *       Catches the common single-pod credential-stuffing case in a
 *       microsecond.</li>
 *   <li><b>Cassandra event log</b> (
 *       {@link DistributedRateLimitService}) — cluster-wide aggregate.
 *       Catches the multi-pod fan-out case where each pod's local
 *       bucket would individually allow but the cluster total
 *       exceeds the cap. Optional: when Cassandra is unreachable or
 *       the {@code app.rate-limit.distributed.enabled} property is
 *       false, the filter falls back to local-only.</li>
 * </ol>
 *
 * <p>The bucket is reset by a {@link Duration#getSeconds() WINDOW.toSeconds()}
 * sliding tail: every request whose timestamp is older than NOW-WINDOW
 * is dropped from the count via lazy GC on each insert.
 */
// Order MUST be GREATER than Spring Security's WebFilterChainProxy
// (registered at -100) so this filter runs AFTER authentication and observes
// the populated SecurityContext / exchange principal. At the previous
// HIGHEST_PRECEDENCE + 30 (≈ Integer.MIN_VALUE) it ran BEFORE the security
// chain, so exchange.getPrincipal() was empty and the revocation check
// silently failed OPEN (a revoked token sailed through). -100 + 30 = -70
// keeps it AFTER security while preserving the original relative ordering
// among the three app filters (RateLimit -70 < DomainGuard -60 < BanGate -50).
@Component
@Order(RateLimitFilter.SECURITY_CHAIN_ORDER + 30)
public class RateLimitFilter implements WebFilter {

    /** Spring Security's {@code WebFilterChainProxy} bean order. Anchoring the
     *  three SecurityContext-reading app filters just AFTER it (rather than at
     *  {@link Ordered#HIGHEST_PRECEDENCE}) is the whole fix. */
    static final int SECURITY_CHAIN_ORDER = -100;

    private static final Logger log = LoggerFactory.getLogger(RateLimitFilter.class);

    // Profile-tunable caps. Defaults match the original hard-coded
    // values (20 attempts per 60 seconds per IP) — the production
    // credential-stuffing defense from the original implementation.
    // The integration-test profile overrides these to wide values so a
    // multi-scenario e2e run sharing one container IP doesn't trip
    // them; the test suite is its own auth-flood by design and isn't
    // the brute-force attacker the cap targets.
    private final Duration window;
    private final int maxPerWindow;
    private final int proxiesInFront;

    /**
     * Path prefixes the limiter applies to. Anything else is passed
     * through. This list intentionally excludes the SSE streams (long-
     * lived) and the high-volume input event surface (already capped
     * in the upstream services).
     */
    private static final String[] LIMITED_PREFIXES = {
            "/api/auth/",
            "/api/admin/actions/",
            "/api/join-requests",
    };

    /** key = remote-IP + "|" + path-prefix → bucket. */
    private final ConcurrentHashMap<String, Bucket> buckets = new ConcurrentHashMap<>();

    /** Lazy provider so the filter still bootstraps if Cassandra
     *  isn't wired (Postgres-only test profile, unit harness). */
    private final ObjectProvider<DistributedRateLimitService> distributedProvider;

    /** Same shape as above — present iff the Cassandra-backed
     *  RevocationListService bean is wired AND
     *  app.revocation.enabled=true. When absent the revocation
     *  check is skipped silently; the gateway is still the primary
     *  enforcement point. */
    private final ObjectProvider<RevocationListService> revocationProvider;

    /** Cassandra-call circuit breaker. Wraps the cluster-wide
     *  recordAndCount() so a slow Cassandra opens the breaker and
     *  the cluster-wide check is skipped (gracefully falling back
     *  to the local bucket) instead of piling up tick latency. */
    private final CircuitBreaker cassandraBreaker;

    public RateLimitFilter(
            ObjectProvider<DistributedRateLimitService> distributedProvider,
            ObjectProvider<RevocationListService> revocationProvider,
            CircuitBreakerRegistry circuitBreakerRegistry,
            @Value("${app.rate-limit.auth.window-seconds:60}") long windowSeconds,
            @Value("${app.rate-limit.auth.max-per-window:20}") int maxPerWindow,
            @Value("${app.rate-limit.proxies-in-front:1}") int proxiesInFront) {
        this.distributedProvider = distributedProvider;
        this.revocationProvider  = revocationProvider;
        this.cassandraBreaker    = circuitBreakerRegistry.circuitBreaker("cassandra");
        this.window = Duration.ofSeconds(windowSeconds);
        this.maxPerWindow = maxPerWindow;
        this.proxiesInFront = proxiesInFront;
    }

    @Override
    public Mono<Void> filter(ServerWebExchange exchange, WebFilterChain chain) {
        String path = exchange.getRequest().getPath().value();

        // Revocation check — runs on EVERY request path, not just the
        // rate-limited prefixes. The gateway is the primary
        // enforcement point; this is defence-in-depth for traffic
        // that somehow bypassed the gateway (e.g. service-to-service
        // on the Compose network) or arrived before the gateway's
        // refresh tick caught a fresh revocation.
        //
        // Errors here must be SWALLOWED (treat as not-revoked) so the
        // request still runs through the downstream chain. The
        // onErrorResume MUST sit between revocationCheck and
        // switchIfEmpty — putting it AFTER switchIfEmpty would catch
        // downstream controller errors too (a Mono.error from
        // @PostMapping handlers gets converted into a fresh retry of
        // chain.filter, which double-writes the response and the
        // framework defaults to 400). Pinned by the diagnostics-gate
        // e2e spec.
        return revocationCheck(exchange)
            .onErrorResume(e -> {
                log.warn("[rate-limit] revocation-check failed: {}", e.getMessage());
                return Mono.empty();
            })
            .switchIfEmpty(Mono.defer(() -> rateLimitCheck(exchange, chain, path)));
    }

    /** Returns a non-empty Mono (the 403 response) iff the principal
     *  is revoked; otherwise empty. */
    private Mono<Void> revocationCheck(ServerWebExchange exchange) {
        RevocationListService rev = revocationProvider.getIfAvailable();
        if (rev == null) return Mono.empty();
        return exchange.getPrincipal()
            .cast(org.springframework.security.authentication.AbstractAuthenticationToken.class)
            .flatMap(auth -> {
                if (auth.getPrincipal() instanceof Jwt jwt) {
                    String casdoorId = Roles.casdoorIdOf(jwt);
                    if (casdoorId != null && rev.isRevoked("subject:" + casdoorId)) {
                        log.warn("[revocation] denied — subject={} path={}",
                                casdoorId, exchange.getRequest().getPath().value());
                        exchange.getResponse().setStatusCode(HttpStatus.FORBIDDEN);
                        exchange.getResponse().getHeaders().add("X-Revoked",
                                rev.reasonFor("subject:" + casdoorId));
                        return exchange.getResponse().setComplete();
                    }
                }
                return Mono.<Void>empty();
            });
    }

    private Mono<Void> rateLimitCheck(ServerWebExchange exchange, WebFilterChain chain, String path) {
        String prefix = matchedPrefix(path);
        if (prefix == null) {
            return chain.filter(exchange);
        }

        String ip = clientIp(exchange, proxiesInFront);
        String key = ip + "|" + prefix;
        Bucket b = buckets.computeIfAbsent(key, k -> new Bucket(window, maxPerWindow));

        if (!b.tryAcquire()) {
            // Local-bucket fast path. Reject without the cluster-wide
            // round-trip — the per-pod cap is already trip-wired.
            log.warn("[rate-limit] {} on {} (key={})", "throttled-local", path, key);
            return reject429(exchange);
        }

        // Local allowed — augment with the cluster-wide check, wrapped
        // in a circuit breaker so a stalled Cassandra opens it and
        // subsequent ticks skip the cluster check (graceful fallback
        // to local-only) instead of piling up call latency.
        DistributedRateLimitService distributed = distributedProvider.getIfAvailable();
        if (distributed == null) {
            return chain.filter(exchange);
        }
        return distributed.recordAndCount(key)
                .transformDeferred(CircuitBreakerOperator.of(cassandraBreaker))
                .onErrorResume(e -> {
                    // Open breaker / Cassandra timeout — log + allow.
                    log.warn("[rate-limit] cluster check skipped (breaker={}): {}",
                            cassandraBreaker.getState(), e.getMessage());
                    return Mono.just(0L);
                })
                .flatMap(count -> {
                    if (count > maxPerWindow) {
                        log.warn("[rate-limit] {} on {} (key={}, cluster={})",
                                "throttled-cluster", path, key, count);
                        return reject429(exchange);
                    }
                    return chain.filter(exchange);
                });
    }

    private Mono<Void> reject429(ServerWebExchange exchange) {
        exchange.getResponse().setStatusCode(HttpStatus.TOO_MANY_REQUESTS);
        exchange.getResponse().getHeaders().add("Retry-After", String.valueOf(window.toSeconds()));
        return exchange.getResponse().setComplete();
    }

    static String matchedPrefix(String path) {
        // Only asks whether the form is open; the moderator console reads it on every refresh.
        if (path.equals("/api/join-requests/status")) return null;
        for (String p : LIMITED_PREFIXES) {
            if (path.startsWith(p)) return p;
        }
        return null;
    }

    /**
     * The caller's address. Each proxy in front appends the address it saw, so only the last
     * {@code proxiesInFront} entries of X-Forwarded-For are ours; anything before them was sent
     * by the caller, who could otherwise pick a fresh bucket for every try.
     */
    static String clientIp(ServerWebExchange exchange, int proxiesInFront) {
        List<String> seen = proxiesInFront < 1 ? List.of()
                : exchange.getRequest().getHeaders().getOrEmpty("X-Forwarded-For").stream()
                        .flatMap(line -> Arrays.stream(line.split(",")))
                        .map(String::trim).filter(s -> !s.isEmpty()).toList();
        if (!seen.isEmpty()) return seen.get(Math.max(0, seen.size() - proxiesInFront));
        InetSocketAddress addr = exchange.getRequest().getRemoteAddress();
        return addr == null ? "unknown" : addr.getAddress().getHostAddress();
    }

    /** Sliding-window counter. Not a true token bucket — adequate for
     *  single-pod throttling. Window + cap come from the outer
     *  filter's @Value-injected fields so the integration-test profile
     *  can crank both wide without touching this code. */
    private static final class Bucket {
        private final AtomicInteger count = new AtomicInteger(0);
        private volatile Instant windowStart = Instant.now();
        private final Duration window;
        private final int maxPerWindow;

        Bucket(Duration window, int maxPerWindow) {
            this.window = window;
            this.maxPerWindow = maxPerWindow;
        }

        synchronized boolean tryAcquire() {
            Instant now = Instant.now();
            if (Duration.between(windowStart, now).compareTo(window) > 0) {
                windowStart = now;
                count.set(0);
            }
            return count.incrementAndGet() <= maxPerWindow;
        }
    }
}
