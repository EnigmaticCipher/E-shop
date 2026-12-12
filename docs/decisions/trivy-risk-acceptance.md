# Decision: accept two CRITICAL CVEs in the ui image

- Found by: Trivy gate in the Jenkins pipeline (build #3, retail-ui)
- CVEs: CVE-2026-47890 and CVE-2026-47892, both in spring-webflux 6.2.19
- Fix available: spring-webflux 7.0.9 (major Spring upgrade, not safe to do in this project timeline)
- Decision: ignore these two CVEs only, through .trivyignore. The gate stays at CRITICAL for everything else.
- Risk accepted by: the team, temporary, review when the upstream sample app upgrades Spring.
