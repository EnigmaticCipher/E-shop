# Jenkins CI/CD

## What it does

Jenkins builds the retail-store services, scans them with Trivy, pushes their Docker images to Amazon ECR, and deploys them to Amazon EKS.

A GitHub webhook triggers the pipeline automatically whenever a push is made to the configured branch.

## The server

- One EC2 instance (Ubuntu, t3.small) with an Elastic IP, created by the persistent Terraform stack (`terraform/persistent/jenkins.tf`).
- It boots from `terraform/persistent/templates/jenkins-user-data.tftpl`, which installs Java, Jenkins LTS, Docker, AWS CLI, kubectl, Helm and Trivy, and adds a 2 GB swap file.
- AWS access comes from the instance profile (`LabInstanceProfile`). No AWS access keys are stored in Jenkins.
- Port 8080 is restricted to the team's IP addresses and GitHub's webhook IP ranges.

## Initial setup

The following steps are performed manually after the first boot:

1. Get the Jenkins URL using `terraform output jenkins_url` from `terraform/persistent`.
2. Retrieve the initial administrator password on the server:

   `sudo cat /var/lib/jenkins/secrets/initialAdminPassword`

3. Open the Jenkins URL, install the suggested plugins and create an administrator user.
4. Create a Pipeline job using **Pipeline script from SCM**:
   - SCM: Git
   - Repository: this project repository
   - Branch: the branch to build
   - Script path: `Jenkinsfile`
5. Under Build Triggers, enable **GitHub hook trigger for GITScm polling**.
6. In GitHub repository Settings → Webhooks, configure:

   `http://<jenkins-ip>:8080/github-webhook/`

   Select `application/json` and push events only.

## The pipeline (Jenkinsfile)

| Stage | What happens |
|---|---|
| Detect changes | Compares the latest commit with the previous one for each `src/<service>` directory. The `BUILD_ALL` parameter can force all services to build. |
| Build, scan and push | Builds the Docker image, scans it with Trivy, then pushes it to ECR tagged with the Jenkins build number. |
| Deploy and verify | Updates the Kubernetes deployment image using `kubectl set image` in the `retail` namespace, then checks the deployment using `kubectl rollout status`. If the rollout fails, the stage prints the pods, recent events and the service logs before failing the build. |

The `cart` service is called `carts` in Kubernetes, so the deploy stage maps the service name to the deployment name explicitly. The ECR repository is still `retail-cart`.

## Trivy security gate and accepted risks

The pipeline uses:

`trivy image --severity CRITICAL --ignore-unfixed --exit-code 1`

A CRITICAL vulnerability causes the build to fail before the image is pushed.

Two CRITICAL findings in `spring-webflux` (CVE-2026-47890 and CVE-2026-47892) caused the initial UI build to fail.

Because fixing these findings requires a major Spring upgrade, they are temporarily accepted and listed in `.trivyignore`.

The justification is documented in:

`docs/decisions/trivy-risk-acceptance.md`

All other CRITICAL findings continue to fail the pipeline.

Two more services produced CRITICAL findings and were handled the same way:

| Service | CVE | Library |
|---|---|---|
| ui | CVE-2026-47890, CVE-2026-47892 | spring-webflux |
| orders | CVE-2026-47884 | spring-webmvc |
| checkout | CVE-2026-137199, CVE-2026-90711 | cross-spawn, proxy-addr |

Five CVEs in total are accepted through `.trivyignore`. The Spring ones need a major upgrade. The Node ones have small fixed versions (cross-spawn 7.1.0, proxy-addr 2.0.8) that should replace the exception when time allows. Note that `.trivyignore` applies to every service in the repository.

## What was verified

- GitHub webhook delivery automatically triggers Jenkins builds.
- Builds failing because of a CRITICAL vulnerability (ui, checkout and orders), followed by successful builds with images pushed to Amazon ECR.
- All five services (ui, catalog, cart, orders, checkout) were built, scanned, pushed and deployed to EKS, with a successful rollout check for each.
- The rollout check caught an unhealthy deployment: the `carts` rollout timed out and failed the build. The cause was outside the pipeline and was fixed separately.
- Jenkins access to EKS using its IAM role, documented in `docs/decisions/jenkins-eks-access.md`.

## Known limitations

- The cart service is called `carts` in Kubernetes, so the Jenkinsfile maps the name explicitly.
- Five CRITICAL CVEs are accepted through `.trivyignore` (see the Trivy section) and should be removed once the packages are upgraded.
- Jenkins currently runs over plain HTTP.
- The GitHub webhook does not use a secret.
- Docker stores the ECR authentication token unencrypted in the Jenkins home directory. The token expires after 12 hours.
- Rollback is currently manual using `kubectl rollout undo`.