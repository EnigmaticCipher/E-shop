#!/bin/bash
# Jenkins server bootstrap for ShopOps (Ubuntu 24.04, t3.small, LabInstanceProfile)
# Runs once as root at first boot via EC2 user-data.
set -euxo pipefail
exec > >(tee /var/log/user-data.log) 2>&1
export DEBIAN_FRONTEND=noninteractive

# ---------- 1. Swap (2 GB RAM is tight for Java builds) ----------
if ! swapon --show | grep -q /swapfile; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# ---------- 2. Base packages ----------
apt-get update -y
apt-get install -y ca-certificates curl wget gnupg unzip git fontconfig apt-transport-https

# ---------- 3. Java 21 (must come BEFORE Jenkins) ----------
apt-get install -y openjdk-21-jre

# ---------- 4. Docker ----------
apt-get install -y docker.io
systemctl enable --now docker

# ---------- 5. Jenkins LTS (2026 signing key) ----------
mkdir -p /etc/apt/keyrings
wget -O /etc/apt/keyrings/jenkins-keyring.asc \
  https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key
echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/" \
  > /etc/apt/sources.list.d/jenkins.list
apt-get update -y
apt-get install -y jenkins

# ---------- 6. Trivy ----------
wget -qO - https://aquasecurity.github.io/trivy-repo/deb/public.key \
  | gpg --dearmor > /usr/share/keyrings/trivy.gpg
echo "deb [signed-by=/usr/share/keyrings/trivy.gpg] https://aquasecurity.github.io/trivy-repo/deb generic main" \
  > /etc/apt/sources.list.d/trivy.list
apt-get update -y
apt-get install -y trivy

# ---------- 7. AWS CLI v2 ----------
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install
rm -rf /tmp/aws /tmp/awscliv2.zip

# ---------- 8. kubectl ----------
# TODO after spike S0: pin to the EKS version (kubectl may differ by one minor version only)
KVER="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
curl -fsSL "https://dl.k8s.io/release/${KVER}/bin/linux/amd64/kubectl" -o /usr/local/bin/kubectl
chmod +x /usr/local/bin/kubectl

# ---------- 9. Helm ----------
curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# ---------- 10. Permissions: jenkins can use Docker ----------
usermod -aG docker jenkins
systemctl restart jenkins
systemctl enable jenkins

# ---------- 11. Done marker + quick report ----------
{
  echo "--- versions ---"
  java -version 2>&1 | head -1
  docker --version
  aws --version
  kubectl version --client
  helm version --short
  trivy --version | head -1
  dpkg -s jenkins | grep Version
} > /var/log/user-data-versions.txt 2>&1 || true
touch /var/log/user-data-done