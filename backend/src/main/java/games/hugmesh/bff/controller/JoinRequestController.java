package games.hugmesh.bff.controller;

import games.hugmesh.bff.model.JoinRequest;
import games.hugmesh.bff.service.JoinRequestService;
import io.swagger.v3.oas.annotations.Operation;
import io.swagger.v3.oas.annotations.tags.Tag;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import org.springframework.http.HttpStatus;
import org.springframework.security.access.prepost.PreAuthorize;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.util.Map;

/** Ask for a games account (anyone), and let people in or refuse them (games mods and games admins). */
@Tag(name = "Join requests", description = "People asking for an account in the games' own sign-in.")
@RestController
@RequestMapping("/api")
public class JoinRequestController {

    private final JoinRequestService service;

    public JoinRequestController(JoinRequestService service) {
        this.service = service;
    }

    public record AskRequest(
            @NotNull @Pattern(regexp = "[A-Za-z0-9][A-Za-z0-9_-]{2,38}",
                    message = "3 to 39 letters, digits, - or _, starting with a letter or digit") String username,
            @NotBlank @Size(max = 60) String displayName,
            @Size(max = 500) String message,
            @NotNull @Size(min = 10, max = 128) String password) {
        /** Keeps the password out of any log line that prints the request. */
        @Override public String toString() { return "AskRequest[username=" + username + "]"; }
    }

    @Operation(summary = "Whether this portal takes requests to join.")
    @GetMapping("/join-requests/status")
    public Mono<Map<String, Boolean>> status() {
        return Mono.just(Map.of("open", service.isEnabled()));
    }

    @Operation(summary = "Ask for a games account. It cannot sign in until a mod or an admin lets it in.")
    @PostMapping("/join-requests")
    @ResponseStatus(HttpStatus.ACCEPTED)
    public Mono<Map<String, String>> ask(@Valid @RequestBody AskRequest req) {
        String message = req.message() == null || req.message().isBlank() ? null : req.message().trim();
        return service.ask(req.username(), req.displayName().trim(), message, req.password())
                .map(row -> Map.of("status", row.status()));
    }

    @Operation(summary = "People waiting to be let in, oldest first.")
    @GetMapping("/mod/join-requests")
    @PreAuthorize("hasAnyRole('MOD','GAMES_ADMIN')")
    public Flux<JoinRequest> waiting() {
        return service.waiting();
    }

    @Operation(summary = "The last 50 decisions, newest first.")
    @GetMapping("/mod/join-requests/decided")
    @PreAuthorize("hasAnyRole('MOD','GAMES_ADMIN')")
    public Flux<JoinRequest> decided() {
        return service.decided();
    }

    @Operation(summary = "Let this person in: their account can sign in from now on.")
    @PostMapping("/mod/join-requests/{id}/let-in")
    @PreAuthorize("hasAnyRole('MOD','GAMES_ADMIN')")
    public Mono<JoinRequest> letIn(@PathVariable long id, @AuthenticationPrincipal Jwt jwt) {
        return service.letIn(id, jwt.getSubject(), jwt.getClaimAsString("name"));
    }

    @Operation(summary = "Refuse this person: their waiting account is deleted and the username is free again.")
    @PostMapping("/mod/join-requests/{id}/refuse")
    @PreAuthorize("hasAnyRole('MOD','GAMES_ADMIN')")
    public Mono<JoinRequest> refuse(@PathVariable long id, @AuthenticationPrincipal Jwt jwt) {
        return service.refuse(id, jwt.getSubject(), jwt.getClaimAsString("name"));
    }
}
