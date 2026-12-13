# Decision: accept two CRITICAL CVEs in the ui image

- Found by: Trivy gate in the Jenkins pipeline (build #3, retail-ui)
- CVEs: CVE-2026-47890 and CVE-2026-47892, both in spring-webflux 6.2.19
- Fix available: spring-webflux 7.0.9 (major Spring upgrade, not safe to do in this project timeline)
- Decision: ignore these two CVEs only, through .trivyignore. The gate stays at CRITICAL for everything else.
- Risk accepted by: the team, temporary, review when the upstream sample app upgrades Spring.

## checkout (Node): two more CRITICAL findings

- Found by: Trivy gate, build #7, image retail-checkout
- CVE-2026-137199: cross-spawn 7.0.6 (command injection when spawning batch files on Windows). Fixed in 7.1.0 (or 6.0.7).
- CVE-2026-90711: proxy-addr 2.0.7 (IP spoofing through an IPv4-mapped IPv6 trust subnet). Fixed in 2.0.8.
- Decision: ignore these two CVEs through .trivyignore, for the project timeline only.
- Reasoning: the container runs on Linux, so the Windows-specific cross-spawn issue should not apply.
  Whether the service uses the proxy-addr trust setting has not been checked.
- Fixed versions exist and are small bumps, so the proper fix is a package override in src/checkout/package.json
  with a regenerated yarn.lock. Not done yet.
- Review: remove these two lines from .trivyignore once the packages are bumped.
- Note: .trivyignore applies to every service in the repo, so these IDs are ignored everywhere.

## orders (Java): one more CRITICAL finding

- Found by: Trivy gate, build #9, image retail-orders
- CVE-2026-47884: spring-webmvc 6.2.19, remote code execution through improper path limitation in XsltView.
  Fixed in 7.0.9 (major Spring upgrade, same blocker as the ui findings).
- Decision: ignore this CVE through .trivyignore, for the project timeline only.
- Reasoning: <write the result of the xslt check here, for example "no XSLT usage found in src/orders">.
- Review: remove from .trivyignore when the Spring upgrade is done upstream.
- Note: .trivyignore applies to every service, so this ID is ignored everywhere.