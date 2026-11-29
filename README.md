# End-to-End CI/CD Pipeline for a Microservices App

**Capstone Project 1** — Build a complete delivery pipeline from a GitHub commit to running containers across Dev, Staging, and Production environments, with quality gates (SonarQube + Trivy), manual production approval, Slack/email notifications, and parameterized rollback.

> **Stack:** GitHub • Jenkins • Docker • Docker Compose • Ansible • SonarQube • Trivy • AWS EC2 • DockerHub

---

## Table of Contents

1. [Architecture](#architecture)
2. [Repository Structure](#repository-structure)
3. [Prerequisites](#prerequisites)
4. [Setup — Local / AWS EC2](#setup)
5. [Jenkins Pipeline (8 Stages, 3 Gates)](#jenkins-pipeline)
6. [Ansible Multi-Environment Deployment](#ansible-multi-environment-deployment)
7. [Ansible Dynamic Inventory (EC2)](#ansible-dynamic-inventory-ec2)
8. [Quality Gates & Security](#quality-gates--security)
9. [Security Hardening & Trivy Remediation](#security-hardening--trivy-remediation)
10. [Rollback Procedure](#rollback-procedure)
<!-- 11. [Demo Checklist for Interviews](#demo-checklist-for-interviews)
11. [What Broke & How We Fixed It](#what-broke--how-we-fixed-it) -->

---

## Architecture

```
Developer push to GitHub
        |
        v (webhook)
   Jenkins Controller
        |
   Jenkinsfile (declarative pipeline)
   ├─ Stage 1: Checkout
   ├─ Stage 2: Build + unit tests (pytest)
   ├─ Stage 3: SonarQube analysis  [GATE 1: quality gate must pass]
   ├─ Stage 4: Docker build + tag (commit SHA)
   ├─ Stage 5: Trivy image scan    [GATE 2: no critical/high CVEs]
   ├─ Stage 6: Push to Docker Hub  (SHA tag + latest)
   ├─ Stage 7: Deploy to Dev  (Ansible, develop branch)
   ├─ input: Manual approval       [GATE 3: production]
   └─ Stage 8: Deploy to Staging/Prod (Ansible, main branch)
        |
   Slack / Email notification (success or failure)
```

**Environments:** Dev, Staging, Production — each with its own Ansible inventory and variable file.

**Services:** `frontend`, `product-service`, `cart-service` (simple Flask APIs, orchestrated with Docker Compose).

---

## Repository Structure

```
End-to-End CICD for Microservices App/
├── README.md
├── ARCHITECTURE.md
├── sonar-project.properties
├── docker-compose.yml
├── .gitignore
├── setup.sh                    # builds the Jenkins image, starts Jenkins + SonarQube
├── build.sh                    # local image build helper
├── scan.sh                     # local Trivy scan helper
├── services/
│   ├── frontend/
│   │   ├── app.py
│   │   ├── requirements.txt
│   │   └── Dockerfile
│   ├── product-service/
│   │   ├── app.py
│   │   ├── requirements.txt
│   │   └── Dockerfile
│   ├── cart-service/
│   │   ├── app.py
│   │   ├── requirements.txt
│   │   └── Dockerfile
│   └── tests/
│       └── test_health.py      # 6 pytest tests, run in stage 2
├── jenkins/
│   ├── Jenkinsfile             # declarative pipeline (source of truth)
│   └── Dockerfile              # agent image: python3, pip, ansible, docker CLI
├── terraform/
│   ├── main.tf                 # root module: vpc + security_groups + iam + ec2
│   ├── variables.tf
│   ├── versions.tf
│   ├── outputs.tf
│   ├── environments/           # one folder + one remote state key per environment
│   │   ├── dev/     { main.tf, backend.tf, terraform.tfvars }
│   │   ├── staging/ { main.tf, backend.tf, terraform.tfvars }
│   │   └── prod/    { main.tf, backend.tf, terraform.tfvars }
│   └── modules/
│       ├── vpc/
│       ├── security_groups/
│       ├── iam/
│       └── ec2/                 # Amazon Linux 2023 AMI + user-data (Docker bootstrap)
├── ansible/
│   ├── ansible.cfg
│   ├── site.yml
│   ├── vault.yml               # committed — AES256 encrypted
│   ├── vault_password.txt      # gitignored — NEVER commit
│   ├── inventory/
│   │   ├── dev/hosts.yml
│   │   ├── staging/hosts.yml
│   │   ├── prod/hosts.yml
│   │   └── aws_ec2.yml         # dynamic inventory plugin
│   ├── group_vars/
│   │   ├── dev.yml
│   │   ├── staging.yml
│   │   └── prod.yml
│   └── roles/
│       ├── docker/
│       │   ├── tasks/main.yml
│       │   └── defaults/main.yml
│       └── deploy_app/
│           ├── tasks/main.yml
│           ├── templates/docker-compose.j2
│           └── vars/main.yml
├── scripts/
│   └── rollback.sh
└── .github/
    └── workflows/
        └── pr-validation.yml
```

---

## Prerequisites

| Tool                    | Purpose                      | Install                                                           |
| ----------------------- | ---------------------------- | ----------------------------------------------------------------- |
| Docker & Docker Compose | Containerize services        | [docker.com](https://docs.docker.com/engine/install/)             |
| Jenkins                 | CI/CD orchestrator           | `docker run -p 8080:8080 jenkins/jenkins:lts`                     |
| SonarQube               | Code quality gate            | `docker run -d --name sonarqube -p 9000:9000 sonarqube:community` |
| Trivy                   | Container vulnerability scan | `aquasec/trivy` (Docker) or binary                                |
| AWS CLI                 | ECR push (optional)          | `pip install awscli`                                              |
| Ansible                 | Config mgmt & deployment     | `pip install ansible`                                             |
| Python 3.11+            | Service runtime              | python.org                                                        |

> **Cost tip:** Run everything on local VMs (Vagrant/VirtualBox) or AWS Free Tier EC2 (t2.micro). Remember to `terraform destroy` / terminate instances when done.

---

## Setup

### 1. Clone / initialize the repo

```bash
cd "E:\PRATIK\Coding\AWS-DevOps\Arbor-project\End-to-End CICD for Microservices App"
git init
git add .
git commit -m "chore: initial project scaffold"
git branch develop
git checkout -b feature/cicd-pipeline
```

### 2. Create GitHub repo & protect branches

- Create a private/public repo on GitHub: `microservices-cicd-capstone`
- Push `main`, `develop`, and feature branches
- Settings → Branches → Add rule for `main`:
  - Require pull request reviews before merging
  - Require status checks to pass
  - Restrict pushes to admins

### 3. Jenkins credentials (Manage Jenkins → Credentials)

| Credential ID     | Type                     | Value                                                                                          |
| ----------------- | ------------------------ | ---------------------------------------------------------------------------------------------- |
| `sonar-token`     | Secret text              | SonarQube token — SonarQube → My Account → Security → Generate token                            |
| `dockerhub-creds` | **Username & password**  | Docker Hub username + password/token. `docker.withRegistry()` **requires this type**           |
| `ansible-vault`   | Secret text              | Vault password used to encrypt `ansible/vault.yml` (they must match or the deploy fails)       |
| `slack-webhook`   | Secret text              | Optional — only needed once the Slack plugin + workspace webhook are configured                |

### 4. SonarQube server + webhook (required for Gate 1)

`waitForQualityGate` only resolves if SonarQube can call Jenkins back:

1. **Manage Jenkins → System → SonarQube servers → New:**
   - Name: `SonarQube` (must match `withSonarQubeEnv('SonarQube')`)
   - Server URL: `http://<EC2-1-PUBLIC-IP>:9000` — **not `localhost`**: the scanner runs in a
     container on another machine, so `localhost` would resolve to itself
   - Server authentication token: `sonar-token`
2. **SonarQube → Administration → Webhooks → Create:**
   - URL: `http://<EC2-1-PUBLIC-IP>:8080/sonarqube-webhook/`

Without step 2 the pipeline blocks in `waitForQualityGate` for 5 minutes and then fails.

---

## Jenkins Pipeline (8 Stages, 3 Gates)

File: `jenkins/Jenkinsfile`

The pipeline is declarative. Stages run in order; a failed gate aborts the build.

**Three gates:**

1. **SonarQube quality gate** — must pass (no bugs, vulnerabilities, code smells above threshold)
2. **Trivy scan** — must find zero `CRITICAL` or `HIGH` vulnerabilities
3. **Manual approval** — required before deploying to Production

**Stages** — source of truth is [`jenkins/Jenkinsfile`](jenkins/Jenkinsfile):

| #  | Stage                        | Notes                                                                                     |
| -- | ---------------------------- | ----------------------------------------------------------------------------------------- |
| 1  | Checkout                     | `IMAGE_TAG` = short commit SHA (images are never tagged `latest` alone)                     |
| 2  | Build & Unit Tests           | `python3 -m pip` + `pytest` → 6 tests; zero collected tests = exit code 5 = build failure  |
| 3  | SonarQube Analysis            | scanner runs in a container (`sonarsource/sonar-scanner-cli`) → **GATE 1** `waitForQualityGate` |
| 4  | Docker Build                  | 3 images from `./services/<svc>` (per-service context), tagged `<sha>` + `latest`          |
| 5  | Trivy Vulnerability Scan     | containerised Trivy → **GATE 2** fails on CRITICAL/HIGH, unfixed CVEs ignored             |
| 6  | Push Images to Registry       | 6 pushes via `docker.withRegistry('https://index.docker.io/v1/', 'dockerhub-creds')`      |
| 7  | Deploy to Dev                 | runs when the branch is `develop` → `ansible-playbook -i inventory/dev/hosts.yml site.yml` |
| 8  | Manual Approval — Production   | **GATE 3** Jenkins `input` step, runs when the branch is `main`                            |
| 9  | Deploy to Staging & Production| runs on `main`, two Ansible runs (staging, then prod) with the vault password credential   |

Environment block actually used:

```groovy
environment {
    REGISTRY       = 'pratik0207'                // Docker Hub account / ECR repo
    APP_NAME       = 'microservices-app'
    ANSIBLE_VAULT  = credentials('ansible-vault')
    PIP_BREAK_SYSTEM_PACKAGES = '1'              // Debian 12 blocks system pip (PEP 668)
}
```

Design decisions worth knowing:

- **No SonarQube URL or token in the Jenkinsfile.** `withSonarQubeEnv('SonarQube')` injects
  `SONAR_HOST_URL` and `SONAR_AUTH_TOKEN` from the server config in *Manage Jenkins → System*,
  so nothing has to change when the IP changes.
- **Branch conditions are written as**
  `when { expression { (env.BRANCH_NAME ?: env.GIT_BRANCH ?: '').contains('develop') } }`
  because `when { branch 'develop' }` silently never matches in a plain (non-multibranch)
  Pipeline job — the stage would be skipped without failing.
- **Ansible always runs after `cd ansible`** so that `ansible/ansible.cfg` is loaded. Run the
  playbook from the repo root instead and `host_key_checking`, the key file and the remote user
  are all silently ignored.
- **Sonar scanner and Trivy run as containers**, so the agent only needs `python3`, `pip`,
  `ansible`, the `docker` CLI and `openssh-client` — see `jenkins/Dockerfile`.
- **`slackSend` / `cleanWs` are wrapped in `try/catch`**, so a missing plugin prints a log line
  instead of failing the build (`NoSuchMethodError` is an `Error`, not an `Exception`).

> The three service images expose **port 8080**, not 80: the containers run as the non-root
> `appuser`, which cannot bind ports below 1024. The host mapping is still `"80:8080"`.

---

## Ansible Multi-Environment Deployment

Separate inventory + variables per environment. `ansible-vault` encrypts secrets (DB passwords, API keys).

### Inventory example (`ansible/inventory/dev/hosts.yml`)

```yaml
dev_servers:
  hosts:
    dev-ec2:
      ansible_host: 65.2.175.17 # from terraform output
      ansible_user: ec2-user
      ansible_ssh_private_key_file: ~/.ssh/CloudOps.pem
  vars:
    ansible_python_interpreter: /usr/bin/python3
```

> The key file lives in the Jenkins container at `/var/jenkins_home/.ssh/CloudOps.pem`
> (copied there by `setup.sh`), and `~` resolves to `/var/jenkins_home` for the `jenkins` user.

### Group vars (`ansible/group_vars/dev.yml`)

```yaml
env: dev
image_tag: latest
registry: pratik0207
app_name: microservices-app
compose_file: docker-compose.yml
services:
  - frontend
  - product-service
  - cart-service
frontend_port: 80
product_port: 5001
cart_port: 5002
```

### Vault (`ansible/vault.yml`)

The file is committed to Git **in encrypted form** (`$ANSIBLE_VAULT;1.1;AES256`) — Ansible
Vault files are safe to share; only the password (`ansible/vault_password.txt`) is gitignored.
Jenkins reads that password from the `ansible-vault` credential and passes it with
`--vault-password-file /tmp/vault_pass.txt`.

```yaml
db_password: "change_me_in_prod"
api_secret: "super-secret-key"
```

Encrypt: `ansible-vault encrypt ansible/vault.yml --vault-password-file ansible/vault_password.txt`

### Role: docker (`ansible/roles/docker/tasks/main.yml`)

The targets run **Amazon Linux 2023** (AMI from the Terraform `ec2` module), so the role uses
`dnf`, not `apt`. It also ships the Docker Compose v2 CLI plugin yourself, because Amazon Linux
does not ship one:

```yaml
- name: Install Docker from the Amazon Linux repositories
  dnf:
    name: docker
    state: present

- name: Ensure Docker service is started and enabled
  service:
    name: docker
    state: started
    enabled: yes

# Only install if `docker compose version` failed - pinned version in roles/docker/defaults
- name: Install the Docker Compose v2 plugin
  get_url:
    url: "https://github.com/docker/compose/releases/download/{{ docker_compose_version }}/docker-compose-linux-{{ docker_compose_arch }}"
    dest: "{{ docker_cli_plugins_dir }}/docker-compose"
    mode: '0755'
  when: docker_compose_check.rc != 0

- name: Add deploy user to docker group
  user:
    name: "{{ ansible_user }}"
    groups: docker
    append: yes
```

The role also contains an rpm repair step: an earlier run had damaged `python3-urllib3` /
`python3-cffi` / `python3-requests` with `pip install --user`, which broke Ansible's own module
execution on the target. It now runs `rpm -V` and `dnf reinstall` only when verification fails.

### Role: deploy_app (`ansible/roles/deploy_app/tasks/main.yml`)

```yaml
- name: Create application directory
  file:
    path: "/opt/{{ app_name }}"
    state: directory
    mode: '0755'

- name: Render docker-compose from template
  template:
    src: docker-compose.j2
    dest: "/opt/{{ app_name }}/docker-compose.yml"
    mode: '0644'

- name: Pull application images
  command: docker compose pull
  args:
    chdir: "/opt/{{ app_name }}"

- name: Start application containers
  command: docker compose up -d --remove-orphans
  args:
    chdir: "/opt/{{ app_name }}"

# Deploy is only "successful" once the app actually answers over HTTP
- name: Wait for the frontend health endpoint
  uri:
    url: "http://127.0.0.1:{{ frontend_port }}/health"
    status_code: 200
  register: health_check
  until: health_check.status == 200
  retries: 30
  delay: 5
```

### Template (`ansible/roles/deploy_app/templates/docker-compose.j2`)

```jinja2
services:
  frontend:
    image: {{ registry }}/frontend:{{ image_tag }}
    restart: unless-stopped
    ports:
      - "{{ frontend_port }}:8080"   # 8080: non-root appuser cannot bind <1024
    environment:
      - PRODUCT_URL=http://product-service:5001
      - CART_URL=http://cart-service:5002
    depends_on:
      product-service:
        condition: service_healthy
      cart-service:
        condition: service_healthy
    networks:
      - app-net

  product-service:
    image: {{ registry }}/product-service:{{ image_tag }}
    restart: unless-stopped
    ports:
      - "{{ product_port }}:5001"
    networks:
      - app-net

  cart-service:
    image: {{ registry }}/cart-service:{{ image_tag }}
    restart: unless-stopped
    ports:
      - "{{ cart_port }}:5002"
    networks:
      - app-net

networks:
  app-net:
    driver: bridge
```

`condition: service_healthy` resolves against the `HEALTHCHECK` declared in each Dockerfile, so
the frontend is not started until both backend services answer `/health`.

### Master playbook (`ansible/site.yml`)

```yaml
- name: Provision and deploy microservices app
  hosts: all
  become: yes
  vars_files:
    - group_vars/{{ env }}.yml
    - vault.yml
  roles:
    - docker
    - deploy_app
```

Run manually for testing — **always from `ansible/`**, otherwise `ansible.cfg`
(host key checking off, private key, remote user) is silently not loaded:

```bash
cd ansible

ansible-playbook -i inventory/dev/hosts.yml site.yml \
  --extra-vars "env=dev image_tag=abc1234 registry=pratik0207" \
  --vault-password-file vault_password.txt
```

---

## Rollback Procedure

File: `scripts/rollback.sh`

```bash
#!/bin/bash
set -euo pipefail
# Usage: ./rollback.sh <environment> <previous_image_tag>
# Example: ./rollback.sh prod abc1234

ENV="${1:?Usage: $0 <dev|staging|prod> <previous_image_tag>}"
PREV_TAG="${2:?Usage: $0 <dev|staging|prod> <previous_image_tag>}"
REGISTRY="${REGISTRY:-pratik0207}"

echo "Rolling back $ENV to image tag $PREV_TAG..."

# Run from ansible/ so ansible.cfg (host_key_checking, private_key_file) is loaded.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR/../ansible"

ansible-playbook -i "inventory/$ENV/hosts.yml" site.yml \
  --extra-vars "env=$ENV image_tag=$PREV_TAG registry=$REGISTRY" \
  --vault-password-file vault_password.txt

echo "Rollback complete. Verify: curl http://<server>:80/health"
```

Jenkins parameterized rollback job:

- String param: `ENVIRONMENT` (dev/staging/prod)
- String param: `PREVIOUS_TAG`
- Build step: shell → `scripts/rollback.sh $ENVIRONMENT $PREVIOUS_TAG`

---

## Quality Gates & Security

| Gate   | Tool          | Fail condition                                                 |
| ------ | ------------- | -------------------------------------------------------------- |
| Gate 1 | SonarQube     | Quality gate status = ERROR (bugs/vulnerabilities/code smells) |
| Gate 2 | Trivy         | Any `CRITICAL` or `HIGH` CVE in image                          |
| Gate 3 | Jenkins input | No production deploy without manual approval                   |

**Shift-left security:** Trivy scans run on every build before images are pushed. Secrets are never in Git — they live in Jenkins credentials + Ansible Vault.

## Security Hardening & Trivy Remediation

After the initial Trivy scans, the following HIGH/MEDIUM findings were remediated across all three service images:

| Finding                                     | Severity | Fix Applied                                                                                                                        |
| ------------------------------------------- | -------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| Container running as `root`                 | HIGH     | Added non-root `appuser` + `USER appuser` directive in all Dockerfiles                                                             |
| Outdated Debian base packages               | MEDIUM   | `apt-get update && apt-get upgrade -y` for OS security patches                                                                     |
| Missing security headers in Flask responses | MEDIUM   | Added `after_request` handler setting `X-Content-Type-Options`, `X-Frame-Options`, `X-XSS-Protection`, `Strict-Transport-Security` |
| Unpinned transitive dependencies            | LOW      | Pinned exact versions in all `requirements.txt` (Flask, Werkzeug, gunicorn)                                                        |

### Remediated Dockerfiles

Each service Dockerfile now:

1. Uses multi-stage build (builder → slim runtime)
2. Runs `apt-get upgrade` for security patches
3. Creates a non-root `appuser` and switches to it with `USER appuser`
4. Sets `FLASK_ENV=production`
5. Keeps `HEALTHCHECK` and `ENTRYPOINT` with gunicorn

### Scan commands

```bash
# Build images
docker build -t pratik0207/product-service:latest ./services/product-service
docker build -t pratik0207/frontend:latest ./services/frontend
docker build -t pratik0207/cart-service:latest ./services/cart-service

# Trivy scan (CRITICAL/HIGH will fail with exit-code 1)
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock aquasec/trivy image \
  --exit-code 1 --severity CRITICAL,HIGH pratik0207/product-service:latest
```

<!-- ### Interview talking point -->

> "I ran Trivy on my container images and found HIGH-severity findings for running as root and outdated base packages. I remediated them by adding a non-root user, running apt-get upgrade in the build stage, adding Flask security headers, and pinning dependency versions. The re-scan passed with zero CRITICAL/HIGH findings."

---

## Ansible Dynamic Inventory (EC2)

Instead of hardcoding public IPs in static inventory files, this project uses the **AWS EC2 dynamic inventory plugin** (`amazon.aws.aws_ec2`). Ansible queries AWS in real-time and groups instances by their tags — so when an EC2 instance is replaced or its IP changes, Ansible picks it up automatically with zero inventory edits.

### 1. Tag your 3 EC2 instances

Tag each instance so Ansible can discover and group them:

| Instance | Tag: `Environment` | Tag: `AnsibleGroup` | Purpose     |
| -------- | ------------------ | ------------------- | ----------- |
| EC2-1    | `dev`              | `dev_servers`       | Development |
| EC2-2    | `staging`          | `staging_servers`   | Staging     |
| EC2-3    | `prod`             | `prod_servers`      | Production  |

```bash
aws ec2 create-tags --resources i-0123456789abcdef0 \
  --tags Key=Environment,Value=dev Key=AnsibleGroup,Value=dev_servers Key=Name,Value=dev-ec2
aws ec2 create-tags --resources i-0123456789abcdef1 \
  --tags Key=Environment,Value=staging Key=AnsibleGroup,Value=staging_servers Key=Name,Value=staging-ec2
aws ec2 create-tags --resources i-0123456789abcdef2 \
  --tags Key=Environment,Value=prod Key=AnsibleGroup,Value=prod_servers Key=Name,Value=prod-ec2
```

**IAM permission:** The machine running Ansible needs `ec2:DescribeInstances` (attach `AmazonEC2ReadOnlyAccess` or use an IAM role).

### 2. Install the AWS collection

```bash
ansible-galaxy collection install amazon.aws
```

### 3. Dynamic inventory file

**`ansible/inventory/aws_ec2.yml`**

```yaml
plugin: amazon.aws.aws_ec2
regions:
  - ap-south-1 # change to your region (e.g., ap-south-1)
keyed_groups:
  - prefix: env
    key: tags.Environment
    separator: ""
  - prefix: group
    key: tags.AnsibleGroup
    separator: ""
hostnames:
  - tag:Name
  - private-dns-name
  - public-ip-address
strict: false
```

This creates groups like `env_dev`, `env_staging`, `env_prod` (from `Environment` tag) and `group_dev_servers`, etc. (from `AnsibleGroup` tag).

### 4. Update `ansible.cfg`

```ini
[defaults]
inventory = ./inventory/aws_ec2.yml
host_key_checking = False
retry_files_enabled = False
stdout_callback = yaml
private_key_file = ~/.ssh/CloudOps.pem
remote_user = ec2-user

[privilege_escalation]
become = yes
vault_password_file = vault_password.txt
```

> Paths in `ansible.cfg` are relative to the directory you run Ansible from, so run every
> Ansible command from inside `ansible/`.

### 5. Test and run

```bash
cd ansible

# See what Ansible discovers
ansible-inventory -i inventory/aws_ec2.yml --graph

# Ping all discovered EC2 instances
ansible all -i inventory/aws_ec2.yml -m ping

# Run playbook against dev environment
ansible-playbook -i inventory/aws_ec2.yml site.yml \
  --extra-vars "env=dev image_tag=abc1234 registry=pratik0207" \
  --vault-password-file vault_password.txt
```

### Why dynamic inventory over static IPs

| Approach                          | Problem                                                                 |
| --------------------------------- | ----------------------------------------------------------------------- |
| Hardcoded IPs in `hosts.yml`      | Break when instance stops/starts, is replaced, or IP changes            |
| Manual `--limit <ip>`             | You must remember and type the IP every run                             |
| **Dynamic inventory (`aws_ec2`)** | **Auto-discovers by tag. Zero IP management. Works with Auto Scaling.** |

Static inventories under `ansible/inventory/{dev,staging,prod}/hosts.yml` are kept as fallback for local testing against `localhost` or specific IPs.

## Infrastructure & Pre-Flight Checklist

### EC2 Architecture (where everything runs)

| Server | Purpose | Size | Runs |
|--------|---------|------|------|
| **EC2-1: Jenkins + SonarQube** | CI/CD server & code quality | t3.medium | Jenkins (port 8080), SonarQube (port 9000), Docker |
| **EC2-2: Dev App** | Dev environment target | t3.micro | Docker, 3 microservices |
| **EC2-3: Staging App** | Staging environment target | t3.micro | Docker, 3 microservices |
| **EC2-4: Prod App** | Production environment target | t3.small | Docker, 3 microservices |

> **Why separate Jenkins from app servers?** Jenkins is the CI/CD brain. App servers are the deployment targets. Keeping them separate mirrors real production architecture.

### One-Time AWS Setup

```bash
# 1. Configure AWS CLI
aws configure

# 2. Create S3 bucket for Terraform state (one per AWS account)
aws s3 mb s3://pratik-terraform-state --region ap-south-1

# 3. Create DynamoDB table for state locking
aws dynamodb create-table \
  --table-name pratik-terraform-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST \
  --region ap-south-1

# 4. Create EC2 Key Pair (note the exact name — must match key_name in tfvars)
aws ec2 create-key-pair --key-name pratik-dev-key --query 'KeyMaterial' --output text > ~/.ssh/pratik-dev-key.pem
chmod 400 ~/.ssh/pratik-dev-key.pem
```

### Terraform — Provision All 3 Environments

```bash
# Dev
cd terraform/environments/dev
terraform init
terraform plan -var-file=terraform.tfvars
terraform apply -var-file=terraform.tfvars -auto-approve
terraform output ec2_public_ip   # Copy this IP → ansible/inventory/dev/hosts.yml

# Staging
cd ../staging
terraform init
terraform plan -var-file=terraform.tfvars
terraform apply -var-file=terraform.tfvars -auto-approve
terraform output ec2_public_ip   # Copy this IP → ansible/inventory/staging/hosts.yml

# Prod
cd ../prod
terraform init
terraform plan -var-file=terraform.tfvars
terraform apply -var-file=terraform.tfvars -auto-approve
terraform output ec2_public_ip   # Copy this IP → ansible/inventory/prod/hosts.yml
```

### Jenkins & SonarQube Setup (on EC2-1)

SSH into EC2-1 (Jenkins server), clone the repo, then:

```bash
# setup.sh builds jenkins/Dockerfile, starts Jenkins + SonarQube, installs plugins
# and copies /home/ec2-user/CloudOps.pem into the container if it is present.
./setup.sh

# Jenkins URL: http://<EC2-1-PUBLIC-IP>:8080
# SonarQube URL: http://<EC2-1-PUBLIC-IP>:9000
```

The custom image matters: stock `jenkins/jenkins:lts` has no `python3`, `pip`, `ansible`,
`openssh-client` or `docker` CLI, and every stage after Checkout would fail with
`command not found` (exit 127). Verify:

```bash
docker exec jenkins python3 --version
docker exec jenkins ansible --version | head -1
docker exec jenkins docker ps     # must NOT print "permission denied" on /var/run/docker.sock
docker exec jenkins ssh -V
```

Then in Jenkins UI:

1. **Manage Jenkins → Credentials → Add** (types matter — see §3 above):
   `sonar-token` (Secret text), `dockerhub-creds` (**Username & password**), `ansible-vault` (Secret text).
2. **Manage Jenkins → Plugins** (installed by `setup.sh`): SonarQube, Docker Pipeline, Ansible,
   Slack Notification, Workspace Cleanup.
3. **Manage Jenkins → System → SonarQube servers:** name `SonarQube` (must match
   `withSonarQubeEnv('SonarQube')`), URL `http://<EC2-1-PUBLIC-IP>:9000`, token `sonar-token` —
   plus a SonarQube webhook `http://<EC2-1-PUBLIC-IP>:8080/sonarqube-webhook/` (see §4 above).
   Use the **public IP, not `localhost`**: the scanner and SonarQube run in different containers.
4. **New Item → Pipeline → `microservices-cicd`** → Pipeline script from SCM → your GitHub repo
   → Branch Specifier `*/develop` (runs Build → Tests → Sonar → Docker → Trivy → Push → Deploy to Dev)
   → Script Path `jenkins/Jenkinsfile`. Switch to `*/main` to demo the approval + staging/prod flow.
5. **GitHub Webhook:** Settings → Webhooks → `http://<EC2-1-PUBLIC-IP>:8080/github-webhook/`.

### Ansible Vault Encryption

```bash
cd ansible

# Create vault password file (gitignored — never commit)
echo "your-secure-vault-password" > vault_password.txt
chmod 600 vault_password.txt

# Encrypt secrets
ansible-vault create vault.yml --vault-password-file vault_password.txt
# Enter: db_password, api_secret, registry_password

# Verify it's encrypted
ansible-vault view vault.yml --vault-password-file vault_password.txt
```

### Update Ansible Inventories with Real IPs

After Terraform outputs the public IPs, replace the placeholders:

| File | Replace |
|------|---------|
| `ansible/inventory/dev/hosts.yml` | `ansible_host:` → `terraform output -raw ec2_public_ip` (from `terraform/environments/dev`) |
| `ansible/inventory/staging/hosts.yml` | `ansible_host:` → staging EC2 public IP |
| `ansible/inventory/prod/hosts.yml` | `ansible_host:` → prod EC2 public IP |

The SonarQube URL is **not** in the Jenkinsfile any more — set it once in
*Manage Jenkins → System → SonarQube servers* (see §4 above).

### Pre-Flight Checklist Before Pushing to GitHub

- [ ] `CloudOps.pem` deleted from repo (private key — never commit)
- [ ] `*.pem` added to `.gitignore`
- [ ] `ansible/vault.yml` is encrypted (run `ansible-vault view` to confirm)
- [ ] `ansible/vault_password.txt` is gitignored and NOT committed
- [ ] All `13.126.90.45` / placeholder IPs replaced with real EC2 IPs from `terraform output`
- [ ] SonarQube server + webhook configured in Jenkins (§4) — not `localhost`
- [ ] `dockerhub-creds` created as **Username & password**, not Secret text
- [ ] Jenkins container has `python3`, `ansible`, `docker` CLI (`jenkins/Dockerfile`)
- [ ] `CloudOps.pem` present at `/var/jenkins_home/.ssh/` inside the Jenkins container
- [ ] Terraform staging/prod files filled (not empty)
- [ ] AWS S3 bucket + DynamoDB table created for remote state
- [ ] Docker Hub account created and `REGISTRY` set in Jenkinsfile

---

## Teardown (stop all costs)

Everything this project creates is removable. Run in this order — the backend bucket and lock
table are what hold the remote state, so they must be destroyed **last**.

```bash
# 1. Destroy the three environments (from the repo root)
for env in dev staging prod; do
  terraform -chdir="terraform/environments/$env" init -input=false
  terraform -chdir="terraform/environments/$env" destroy \
    -var-file=terraform.tfvars -auto-approve
done

# 2. Empty + delete the remote-state bucket (state files live in dev/ staging/ prod/)
aws s3 rb s3://pratik-terraform-state --force --region ap-south-1

# 3. Delete the state-lock table
aws dynamodb delete-table \
  --table-name pratik-terraform-lock --region ap-south-1

# 4. Delete local state leftovers so a re-run starts clean
rm -rf terraform/environments/*/.terraform terraform/environments/*/terraform.tfstate*

# 5. Terminate the Jenkins/SonarQube server (EC2-1) and any volumes it left behind
aws ec2 terminate-instances --instance-ids <EC2-1-INSTANCE-ID> --region ap-south-1
```

Verify nothing is left running:

```bash
aws ec2 describe-instances --region ap-south-1 \
  --filters "Name=instance-state-name,Values=running" \
  --query "Reservations[].Instances[].[InstanceId,Tags[?Key=='Name'].Value|[0]]" --output table
aws s3 ls
aws dynamodb list-tables --region ap-south-1
```

---

<!-- 
## Demo Checklist for Interviews

<!--
## Demo Checklist for Interviews

- [ ] GitHub repo with `main`, `develop`, feature branches and PR review
- [ ] Jenkinsfile committed (declarative pipeline, 8 stages)
- [ ] SonarQube quality gate shown passing (screenshot)
- [ ] Trivy scan blocking a build with a critical CVE (screenshot of failure)
- [ ] Versioned image tags (`<sha>`, not just `latest`) in Docker Hub/ECR
- [ ] Ansible inventories for dev / staging / prod
- [ ] Ansible Vault used for secrets
- [ ] Manual approval gate before production (screenshot of Jenkins input step)
- [ ] Slack/email notification on pipeline success/failure
- [ ] Rollback demo: deploy bad tag → rollback to previous tag → service healthy
- [ ] README with architecture diagram
- [ ] "What broke and how we fixed it" write-up (see below)

---

## What Broke & How We Fixed It

> Interviewers love this story. Keep a real example from your build.

**Example:** First production deploy failed because the `product-service` container crashed on startup — the `DATABASE_URL` env var wasn't injected in the Jinja2 template, so the app couldn't connect.

**Fix:**
1. Added `environment` block to `docker-compose.j2` for `product-service`
2. Added `depends_on` and a healthcheck with `start_period`
3. Re-ran Ansible playbook; verified `/health` returns 200
4. Documented in runbook: "Always define DB env vars + healthchecks before marking a service healthy"

**What to say in interview:** *"I learned not to trust 'container started' as healthy — I added HTTP health checks with retries so Ansible only marks a deploy successful after the app actually responds."*

---

## Stretch Goals (stand out in interviews)

- [ ] Jenkins agent: controller + worker (distributed builds)
- [ ] Jenkins Shared Library for reusable pipeline functions
- [ ] Nginx reverse proxy with blue-green deployment between two app versions
- [ ] AWS ECR instead of Docker Hub (with IAM role for EC2)
- [ ] GitHub branch protection requiring the Jenkins pipeline to pass before merge

---
 -->
