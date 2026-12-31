package games.hugmesh.vnbuilder.build;

import games.hugmesh.vnbuilder.entity.*;
import games.hugmesh.vnbuilder.repository.VnBuildJobRepository;
import games.hugmesh.vnbuilder.repository.VnProjectRepository;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import reactor.core.publisher.Mono;
import reactor.core.scheduler.Schedulers;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.OffsetDateTime;
import java.util.Comparator;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/**
 * Mirror of the rpg-builder worker: claim → render → export → upload.
 * The export phase iterates the project's Acts and produces one
 * {@code bundle/<act-slug>/index.html} per. With godot-enabled=false
 * the worker writes stub HTML so the upload + register flow is still
 * exercised end-to-end.
 */
@Component
public class GodotCompileWorker {

    private static final Logger log = LoggerFactory.getLogger(GodotCompileWorker.class);

    private final VnBuildJobRepository jobs;
    private final VnProjectRepository projects;
    private final VnGodotProjectRenderer renderer;
    private final GodotExporter exporter;
    private final BffUploadClient bff;
    private final Path workdir;
    private final boolean godotEnabled;
    private final AtomicBoolean inFlight = new AtomicBoolean(false);

    public GodotCompileWorker(VnBuildJobRepository jobs, VnProjectRepository projects,
                              VnGodotProjectRenderer renderer, GodotExporter exporter,
                              BffUploadClient bff,
                              @Value("${app.build.workdir}") String workdirCfg,
                              @Value("${app.build.godot-enabled}") boolean godotEnabled) {
        this.jobs = jobs; this.projects = projects; this.renderer = renderer;
        this.exporter = exporter; this.bff = bff;
        this.workdir = Path.of(workdirCfg); this.godotEnabled = godotEnabled;
    }

    @Scheduled(fixedDelayString = "${app.build.tick:PT5S}")
    public void tick() {
        if (!inFlight.compareAndSet(false, true)) return;
        jobs.claimNextQueued()
                .flatMap(this::execute)
                .doFinally(s -> inFlight.set(false))
                .subscribe(ok -> {}, err -> log.warn("[worker] tick aborted", err));
    }

    /** Package-private so the full pipeline (render → export → package → upload → status)
     *  is unit-testable end to end with test-double collaborators. Mirrors the rpg-builder
     *  worker. */
    Mono<VnBuildJob> execute(VnBuildJob job) {
        log.info("[worker] executing VN build {} for project {}", job.getId(), job.getProjectId());
        return projects.findById(job.getProjectId())
                .switchIfEmpty(Mono.error(new IllegalStateException("project gone")))
                .flatMap(project -> Mono.fromCallable(() -> Files.createDirectories(buildDir(job)))
                        .subscribeOn(Schedulers.boundedElastic())
                        .then(renderer.render(project, buildDir(job)))
                        .flatMap(rendered -> setStatus(job, BuildStatus.EXPORTING, 40, "rendered " + rendered.orderedActs().size() + " acts")
                                .flatMap(j -> exportAndPackage(j, project, rendered.orderedActs())))
                        .flatMap(zip -> uploadAndFinish(job, zip)))
                .onErrorResume(err -> fail(job, err.toString()));
    }

    private Path buildDir(VnBuildJob job) {
        return workdir.resolve(job.getProjectId().toString()).resolve(job.getId().toString());
    }

    private Mono<byte[]> exportAndPackage(VnBuildJob job, VnProject project, List<VnAct> acts) {
        return Mono.fromCallable(() -> doExportAndPackage(job, project, acts)).subscribeOn(Schedulers.boundedElastic());
    }

    private byte[] doExportAndPackage(VnBuildJob job, VnProject project, List<VnAct> acts) throws IOException {
        Path bd = buildDir(job);
        Path godotSrc = bd.resolve("godot-src");
        Path stage = bd.resolve("stage");
        Files.createDirectories(stage.resolve("bundle"));

        // In the author's order, not the alphabet's: this is the chapter order players see.
        List<String> actOrder = acts.stream().map(VnAct::getSlug).toList();
        List<Path> actDirs = listActDirs(godotSrc).stream()
                .sorted(Comparator.comparingInt(d -> {
                    int i = actOrder.indexOf(d.getFileName().toString());
                    return i < 0 ? Integer.MAX_VALUE : i;
                }))
                .toList();
        if (actDirs.isEmpty()) {
            actDirs = List.of(godotSrc.resolve("acts/main"));
            Path bundleAct = stage.resolve("bundle/main");
            Files.createDirectories(bundleAct);
            if (godotEnabled) {
                exporter.exportWeb(godotSrc, bundleAct.resolve("index.html"));
            } else {
                writeStubBundle(bundleAct, project, "main");
            }
        } else {
            // Whole-project export runs ONCE, then is copied into each act's bundle dir
            // (the act a chapter boots is selected at runtime). Disabled mode writes a
            // per-act stub so zip → manifest → upload → register still runs end-to-end.
            Path firstExported = null;
            for (Path ad : actDirs) {
                String actSlug = ad.getFileName().toString();
                Path bundleAct = stage.resolve("bundle/" + actSlug);
                Files.createDirectories(bundleAct);
                if (godotEnabled) {
                    if (firstExported == null) {
                        exporter.exportWeb(godotSrc, bundleAct.resolve("index.html"));
                        firstExported = bundleAct;
                    } else {
                        copyBundle(firstExported, bundleAct);
                    }
                } else {
                    // Inline scenes_data.json into the stub HTML so the
                    // produced bundle still teaches the host shell what
                    // the VN looks like (helpful for review previews).
                    Path data = ad.resolve("scenes_data.json");
                    String inlinedJson = Files.exists(data) ? Files.readString(data, StandardCharsets.UTF_8) : "{}";
                    writeStubBundle(bundleAct, project, actSlug, inlinedJson);
                }
            }
        }

        // Stub-ship guard (defense in depth): when real export is ON, no staged
        // act may carry an empty/absent index.wasm. GodotExporter already rejects
        // a stub-shaped export, but this re-checks the WHOLE staged tree just before
        // upload so a placeholder can never reach the BFF when godot-enabled=true.
        if (godotEnabled) {
            assertNoStubBundles(stage.resolve("bundle"));
        }

        String manifest = """
                {
                  "schema_version": 2,
                  "game": { "slug": "%s", "name": "%s", "description": "%s" },
                  "built_by": "hugmesh-vn-builder",
                  "built_at": "%s"
                }
                """.formatted(project.getSlug(), escape(project.getDisplayName()),
                              escape(project.getDescription() != null ? project.getDescription() : ""),
                              OffsetDateTime.now());
        Files.writeString(stage.resolve("manifest.json"), manifest, StandardCharsets.UTF_8);

        // Real chapters columns: (game_id, slug UNIQUE, name,
        // sort_order, asset_url, scene_type). Slug is globally unique
        // — namespace per-game with "<game>-<act>". See rpg-builder
        // GodotCompileWorker for the long-form rationale.
        StringBuilder sql = new StringBuilder();
        sql.append("INSERT INTO games (slug, name, description) VALUES ('")
           .append(project.getSlug()).append("', '")
           .append(escape(project.getDisplayName())).append("', '")
           .append(escape(project.getDescription() != null ? project.getDescription() : ""))
           .append("') ON CONFLICT (slug) DO UPDATE SET name = EXCLUDED.name, description = EXCLUDED.description;\n");
        int order = 0;
        for (Path ad : actDirs) {
            String actSlug = ad.getFileName().toString();
            String chapterSlug = project.getSlug() + "-" + actSlug;
            String actName = acts.stream()
                    .filter(a -> actSlug.equals(a.getSlug()) && a.getName() != null && !a.getName().isBlank())
                    .map(VnAct::getName).findFirst().orElse(actSlug);
            sql.append("INSERT INTO chapters (game_id, slug, name, sort_order, asset_url, scene_type) VALUES (")
               .append("(SELECT id FROM games WHERE slug = '").append(project.getSlug()).append("'), '")
               .append(chapterSlug).append("', '")
               .append(escape(actName)).append("', ").append(order++)
               // asset_url is a path WITHIN the unpacked version dir.
               // BFF's GameUploadService strips the `bundle/` prefix on
               // extract, so the chapter row must record the post-strip
               // path. See the RPG-side worker for the full rationale.
               .append(", '").append(actSlug).append("/index.html', 'vn')")
               .append(" ON CONFLICT (slug) DO UPDATE SET name = EXCLUDED.name, sort_order = EXCLUDED.sort_order, asset_url = EXCLUDED.asset_url;\n");
        }
        // Open to every player on publish, as the rpg-builder worker does. Without this row
        // the game is in the catalogue but no player may launch it. NOT EXISTS, not
        // ON CONFLICT: scope_value is NULL here, and NULLs never conflict in the unique key.
        sql.append("INSERT INTO game_access (game_id, scope, scope_value, granted_by, granted_at) ")
           .append("SELECT g.id, 'all', NULL, 'system:vn-builder', NOW() FROM games g WHERE g.slug = '")
           .append(project.getSlug())
           .append("' AND NOT EXISTS (SELECT 1 FROM game_access ga WHERE ga.game_id = g.id ")
           .append("AND ga.scope = 'all' AND ga.scope_value IS NULL);\n");
        // Every input device, as changelog 067 gives the built-in games (hugmesh-games#15): with
        // app.input.gate3-enabled on, a game without rows gets every such event refused. A game
        // that already has a list keeps it, so publishing again never undoes an admin's change.
        sql.append("INSERT INTO game_event_support (game_slug, event_kind, event_type, direction) ")
           .append("SELECT '").append(project.getSlug()).append("', t.kind, t.type, 'both' ")
           .append("FROM input_event_types t WHERE t.kind IN ('gamepad', 'keyboard', 'mouse', 'touch') ")
           .append("AND NOT EXISTS (SELECT 1 FROM game_event_support s WHERE s.game_slug = '")
           .append(project.getSlug())
           .append("' AND s.event_kind IN ('gamepad', 'keyboard', 'mouse', 'touch')) ")
           .append("ON CONFLICT (game_slug, event_kind, event_type) DO NOTHING;\n");
        Files.writeString(stage.resolve("register.sql"), sql.toString(), StandardCharsets.UTF_8);

        ByteArrayOutputStream baos = new ByteArrayOutputStream();
        try (ZipOutputStream zos = new ZipOutputStream(baos)) {
            try (var walk = Files.walk(stage)) {
                walk.filter(Files::isRegularFile).forEach(p -> {
                    String rel = stage.relativize(p).toString().replace('\\', '/');
                    try {
                        zos.putNextEntry(new ZipEntry(rel));
                        zos.write(Files.readAllBytes(p));
                        zos.closeEntry();
                    } catch (IOException io) { throw new RuntimeException(io); }
                });
            }
        }
        return baos.toByteArray();
    }

    private List<Path> listActDirs(Path godotSrc) throws IOException {
        Path actsDir = godotSrc.resolve("acts");
        if (!Files.exists(actsDir)) return List.of();
        try (var s = Files.list(actsDir)) {
            return s.filter(Files::isDirectory).sorted().toList();
        }
    }

    /** Copy a produced bundle ({@code index.html/js/wasm/pck}) from one act dir to
     *  another — multi-act games reuse the single whole-project export across chapters. */
    private static void copyBundle(Path src, Path dst) throws IOException {
        try (var files = Files.list(src)) {
            for (Path f : files.filter(Files::isRegularFile).toList()) {
                Files.copy(f, dst.resolve(f.getFileName()), StandardCopyOption.REPLACE_EXISTING);
            }
        }
    }

    /**
     * Fail the build if any staged act bundle carries an empty/absent
     * {@code index.wasm} while real export is enabled — a stub must never be
     * uploaded as if it were a real export. A real Godot Web export's
     * {@code index.wasm} is multi-MB; a zero-byte one is the dev-stub signature.
     */
    private static void assertNoStubBundles(Path bundleRoot) throws IOException {
        if (!Files.isDirectory(bundleRoot)) return;
        try (var acts = Files.list(bundleRoot)) {
            for (Path act : acts.filter(Files::isDirectory).toList()) {
                Path wasm = act.resolve("index.wasm");
                if (!Files.exists(wasm) || Files.size(wasm) == 0) {
                    throw new IOException("refusing to ship a STUB bundle: "
                            + act.getFileName() + "/index.wasm is empty/absent while "
                            + "app.build.godot-enabled=true (real Godot export must produce real WASM)");
                }
            }
        }
    }

    private void writeStubBundle(Path bundleAct, VnProject project, String actSlug) throws IOException {
        writeStubBundle(bundleAct, project, actSlug, "{}");
    }

    private void writeStubBundle(Path bundleAct, VnProject project, String actSlug, String inlineJson) throws IOException {
        String displayName = project != null ? project.getDisplayName() : actSlug;
        String html = "<!DOCTYPE html><html><head><meta charset='utf-8'><title>"
                + escape(displayName) + " — " + actSlug + "</title></head><body>"
                + "<h1>" + escape(displayName) + " (" + actSlug + ")</h1>"
                + "<p>Stub VN bundle — replace once <code>app.build.godot-enabled=true</code>.</p>"
                + "<pre id='dataset'>" + escapeHtml(inlineJson) + "</pre>"
                + "</body></html>";
        Files.writeString(bundleAct.resolve("index.html"), html, StandardCharsets.UTF_8);
        Files.write(bundleAct.resolve("index.js"), new byte[]{});
        Files.write(bundleAct.resolve("index.wasm"), new byte[]{});
        Files.write(bundleAct.resolve("index.pck"), new byte[]{});
    }

    private Mono<VnBuildJob> uploadAndFinish(VnBuildJob job, byte[] zip) {
        return setStatus(job, BuildStatus.UPLOADING, 80, "uploading " + zip.length + " bytes")
                .flatMap(j -> bff.upload(zip, job.getTargetSlug() + ".zip", j.getBearerToken())
                        .flatMap(resp -> done(j, resp)));
    }

    private Mono<VnBuildJob> setStatus(VnBuildJob j, BuildStatus s, int pct, String line) {
        j.setStatus(s); j.setProgressPct(pct); j.setLogTail(append(j.getLogTail(), line));
        return jobs.save(j);
    }

    private Mono<VnBuildJob> done(VnBuildJob j, String resp) {
        j.setStatus(BuildStatus.DONE); j.setProgressPct(100); j.setFinishedAt(OffsetDateTime.now());
        j.setLogTail(append(j.getLogTail(), "BFF accepted: " + (resp == null ? "" : resp.replace('\n', ' '))));
        return jobs.save(j);
    }

    private Mono<VnBuildJob> fail(VnBuildJob j, String message) {
        log.warn("[worker] VN build {} failed: {}", j.getId(), message);
        j.setStatus(BuildStatus.FAILED);
        j.setErrorMessage(message);
        j.setFinishedAt(OffsetDateTime.now());
        j.setLogTail(append(j.getLogTail(), "FAILED: " + message));
        return jobs.save(j);
    }

    private static String append(String tail, String line) {
        String next = (tail == null ? "" : tail) + "[" + OffsetDateTime.now() + "] " + line + "\n";
        if (next.length() > 4096) next = next.substring(next.length() - 4096);
        return next;
    }

    private static String escape(String s) {
        if (s == null) return "";
        return s.replace("\\", "\\\\").replace("'", "''").replace("\"", "\\\"");
    }

    private static String escapeHtml(String s) {
        if (s == null) return "";
        return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
    }
}
