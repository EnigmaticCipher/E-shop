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
| Deploy and verify | Updates the Kubernetes deployment image using `kubectl set image` in the `retail` namespace, then checks the deployment using `kubectl rollout status`. |

## Trivy security gate and accepted risks

The pipeline uses:

`trivy image --severity CRITICAL --ignore-unfixed --exit-code 1`

A CRITICAL vulnerability causes the build to fail before the image is pushed.

Two CRITICAL findings in `spring-webflux` (CVE-2026-47890 and CVE-2026-47892) caused the initial UI build to fail.

Because fixing these findings requires a major Spring upgrade, they are temporarily accepted and listed in `.trivyignore`.

The justification is documented in:

`docs/decisions/trivy-risk-acceptance.md`

All other CRITICAL findings continue to fail the pipeline.

## What was verified

- GitHub webhook delivery automatically triggers Jenkins builds.
- A build failing because of a CRITICAL vulnerability.
- A subsequent successful build with an image pushed to Amazon ECR.
- Successful deployment and rollout verification for the UI service.
- Jenkins access to EKS using its IAM role, documented in `docs/decisions/jenkins-eks-access.md`.

## Known limitations

- The complete pipeline has been tested on the UI service only. The other four services use the same pipeline implementation but have not yet been fully verified.
- Jenkins currently runs over plain HTTP.
- The GitHub webhook does not use a secret.
- Docker stores the ECR authentication token unencrypted in the Jenkins home directory. The token expires after 12 hours.
- Rollback is currently manual using `kubectl rollout undo`.
