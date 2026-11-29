#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JENKINS_IMAGE="microservices-jenkins:lts"
SOCK_GID="$(stat -c '%g' /var/run/docker.sock)"

echo "=========================================="
echo "1. Building Jenkins image (python3, ansible, docker CLI)..."
echo "=========================================="
docker build -t "$JENKINS_IMAGE" "$REPO_DIR/jenkins"

echo "=========================================="
echo "2. Starting Jenkins Container..."
echo "=========================================="
# Remove existing container if re-running (preserves jenkins_home volume)
docker rm -f jenkins 2>/dev/null || true

docker run -d \
  --name jenkins \
  --restart unless-stopped \
  --group-add "$SOCK_GID" \
  -p 8080:8080 \
  -p 50000:50000 \
  -v jenkins_home:/var/jenkins_home \
  -v /var/run/docker.sock:/var/run/docker.sock \
  "$JENKINS_IMAGE"

echo "Waiting for Jenkins to initialize..."
until docker exec jenkins test -f /var/jenkins_home/secrets/initialAdminPassword 2>/dev/null; do
  sleep 3
done

echo "=========================================="
echo "3. Installing Jenkins Plugins..."
echo "=========================================="
# Uses Jenkins' built-in plugin installation manager CLI
docker exec -u root jenkins jenkins-plugin-cli --plugins \
  sonar \
  docker-workflow \
  ansible \
  slack \
  workflow-aggregator \
  ws-cleanup

echo "Restarting Jenkins to activate plugins..."
docker restart jenkins

# Copy the app-server SSH key into the container if it is on the host.
if [ -f /home/ec2-user/CloudOps.pem ]; then
  echo "Copying CloudOps.pem into the Jenkins container..."
  docker exec -u root jenkins mkdir -p /var/jenkins_home/.ssh
  docker cp /home/ec2-user/CloudOps.pem jenkins:/var/jenkins_home/.ssh/CloudOps.pem
  docker exec -u root jenkins chown -R jenkins:jenkins /var/jenkins_home/.ssh
  docker exec -u root jenkins chmod 700 /var/jenkins_home/.ssh
  docker exec -u root jenkins chmod 600 /var/jenkins_home/.ssh/CloudOps.pem
fi

echo "=========================================="
echo "4. Starting SonarQube Container..."
echo "=========================================="
docker rm -f sonarqube 2>/dev/null || true

docker run -d \
  --name sonarqube \
  --restart unless-stopped \
  -p 9000:9000 \
  -v sonarqube_data:/opt/sonarqube/data \
  -v sonarqube_extensions:/opt/sonarqube/extensions \
  sonarqube:community

echo "=========================================="
echo "5. Pulling Trivy Image..."
echo "=========================================="
docker pull aquasec/trivy:latest

# Wait for Jenkins to come back up after restart
until docker exec jenkins test -f /var/jenkins_home/secrets/initialAdminPassword 2>/dev/null; do
  sleep 2
done
ADMIN_PASS=$(docker exec jenkins cat /var/jenkins_home/secrets/initialAdminPassword)

echo ""
echo "=========================================="
echo "Setup Complete!"
echo "=========================================="
echo "Jenkins URL:      http://localhost:8080"
echo "Initial Password: ${ADMIN_PASS}"
echo ""
echo "SonarQube URL:    http://<EC2-PUBLIC-IP>:9000 (Default login: admin / admin)"
echo ""
echo "Verify tools inside Jenkins:"
echo "  docker exec jenkins python3 --version"
echo "  docker exec jenkins ansible --version | head -1"
echo "  docker exec jenkins docker ps"
echo ""
echo "Next Manual Steps:"
echo "1. Log into SonarQube -> My Account -> Security -> Generate a token."
echo "2. Jenkins -> Credentials -> add:"
echo "   - sonar-token     (Secret text)"
echo "   - dockerhub-creds (Username with password - Docker Hub login)"
echo "   - ansible-vault   (Secret text - vault password)"
echo "3. Jenkins -> Manage Jenkins -> System -> SonarQube servers:"
echo "   name 'SonarQube', URL http://<EC2-PUBLIC-IP>:9000, token 'sonar-token'"
echo "4. SonarQube -> Administration -> Webhooks:"
echo "   http://<EC2-PUBLIC-IP>:8080/sonarqube-webhook/"
echo "=========================================="
