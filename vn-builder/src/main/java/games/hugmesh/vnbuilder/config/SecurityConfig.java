package games.hugmesh.vnbuilder.config;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.convert.converter.Converter;
import org.springframework.security.authentication.AbstractAuthenticationToken;
import org.springframework.security.config.annotation.method.configuration.EnableReactiveMethodSecurity;
import org.springframework.security.config.annotation.web.reactive.EnableWebFluxSecurity;
import org.springframework.security.config.web.server.ServerHttpSecurity;
import org.springframework.security.core.GrantedAuthority;
import org.springframework.security.core.authority.SimpleGrantedAuthority;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationToken;
import org.springframework.security.oauth2.server.resource.authentication.ReactiveJwtAuthenticationConverterAdapter;
import org.springframework.security.web.server.SecurityWebFilterChain;
import reactor.core.publisher.Mono;

import java.util.ArrayList;
import java.util.Collection;
import java.util.List;
import java.util.Map;

@Configuration
@EnableWebFluxSecurity
@EnableReactiveMethodSecurity
public class SecurityConfig {

    @Bean
    public SecurityWebFilterChain springSecurityFilterChain(ServerHttpSecurity http) {
        return http
                .csrf(ServerHttpSecurity.CsrfSpec::disable)
                .authorizeExchange(auth -> auth
                        .pathMatchers("/actuator/health", "/actuator/info").permitAll()
                        .pathMatchers("/v3/api-docs/**", "/swagger-ui/**", "/swagger-ui.html").permitAll()
                        .anyExchange().authenticated())
                .oauth2ResourceServer(o -> o.jwt(jwt -> jwt.jwtAuthenticationConverter(jwtConverter())))
                .build();
    }

    private static Converter<Jwt, Mono<AbstractAuthenticationToken>> jwtConverter() {
        return new ReactiveJwtAuthenticationConverterAdapter(jwt -> {
            Collection<GrantedAuthority> authorities = new ArrayList<>();
            authorities.add(new SimpleGrantedAuthority("ROLE_USER"));
            for (String name : extractRoleNames(jwt)) {
                for (String role : authoritiesFor(name)) {
                    authorities.add(new SimpleGrantedAuthority(role));
                }
            }
            // Casdoor's legacy isAdmin boolean; mirrors the BFF + rpg-builder.
            Object isAdmin = jwt.getClaim("isAdmin");
            if (Boolean.TRUE.equals(isAdmin)) {
                authorities.add(new SimpleGrantedAuthority("ROLE_ADMIN"));
            }
            return new JwtAuthenticationToken(jwt, authorities);
        });
    }

    /**
     * Platform role names as the controllers' bare names. Casdoor roles carry a {@code ROLE_} prefix on this
     * platform ({@code ROLE_GAMES_PUBLISHER}), which would otherwise become {@code ROLE_ROLE_...} and never match
     * {@code hasAnyRole('ADMIN','PUBLISHER')}. The games-namespaced roles also grant the bare capability they stand
     * for, exactly as the BFF's CasdoorAuthorities reads them.
     */
    static List<String> authoritiesFor(String raw) {
        String s = raw == null ? "" : raw.trim();
        if (s.length() >= 5 && s.regionMatches(true, 0, "ROLE_", 0, 5)) {
            s = s.substring(5).trim();
        }
        String name = s.toUpperCase(java.util.Locale.ROOT);
        if (name.isEmpty()) {
            return List.of();
        }
        return switch (name) {
            case "GAMES_PUBLISHER" -> List.of("ROLE_GAMES_PUBLISHER", "ROLE_PUBLISHER");
            case "GAMES_PRODUCER" -> List.of("ROLE_GAMES_PRODUCER", "ROLE_PRODUCER");
            case "GAMES_ADMIN" -> List.of("ROLE_GAMES_ADMIN", "ROLE_ADMIN");
            default -> List.of("ROLE_" + name);
        };
    }

    @SuppressWarnings("unchecked")
    private static List<String> extractRoleNames(Jwt jwt) {
        Object raw = jwt.getClaim("roles");
        if (!(raw instanceof List<?> list)) return List.of();
        List<String> out = new ArrayList<>();
        for (Object item : list) {
            if (item instanceof String s && !s.isBlank()) {
                out.add(s.trim());
            } else if (item instanceof Map<?, ?> m) {
                Object name = m.get("name");
                if (name instanceof String s && !s.isBlank()) {
                    out.add(s.trim());
                }
            }
        }
        return out;
    }
}
