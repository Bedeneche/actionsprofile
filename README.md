# CI/CD with GitHub Actions: build, test, scan, publish to ECR and run on ECS

I built this project to **learn GitHub Actions**. It started as a simple build-and-test pipeline for the
vProfile Java application and grew, one problem at a time, into a full pipeline that scans the code,
publishes a Docker image to Amazon ECR, and runs the application on Amazon ECS (Fargate), created with Terraform.

| Area | Tool |
|---|---|
| CI | GitHub Actions (Maven build, tests, Checkstyle) |
| Security scan | Trivy (filesystem scan, JSON report, build fails on findings) |
| Container | Docker, Amazon ECR |
| Infrastructure as code | Terraform (IAM, ECS Fargate, CloudWatch logs, security group) |
| Runtime | Amazon ECS on Fargate |
| App | vProfile (Spring MVC, Tomcat, MySQL, Memcached, RabbitMQ) |

## 1. What the finished project looks like

**The application is running on ECS and reachable in the browser** (port 8080 on the task's public IP).

![vProfile login page served from ECS](docs/images/07-app-login-page.png)

![vProfile profile page after login](docs/images/08-app-profile-page.png)

**The GitHub Actions history.** Runs #10 to #13 failed while I fixed the Docker build, the Trivy scan and the `pom.xml`. Run #14 is the first fully green run (2m 46s).

![GitHub Actions workflow runs](docs/images/01-github-actions-runs.png)

**The image in Amazon ECR**, tagged with the Git commit that built it.

![ECR image tagged with the commit SHA](docs/images/04-ecr-image.png)

**The IAM policy** that lets Terraform create the roles and ECS resources (created and attached to my IAM user).

![IAM policy VprofileTerraformIamProvisioning created](docs/images/03-iam-policy-created.png)

**The ECS service is Active**, and **the task is Running and Healthy** (task definition `vprofile-demo:3`).

![ECS service vprofile-service Active](docs/images/05-ecs-service-active.png)

![ECS task Running and Healthy](docs/images/06-ecs-task-healthy.png)

**The GitHub Environment `production`** holds the secrets and variable used by the publish job.

![GitHub environment production](docs/images/02-github-environment-production.png)

## 2. How the project grew

1. **Build and test.** A workflow that runs on every push: Maven build, unit tests and Checkstyle, with the WAR file saved as an artifact.
2. **Trivy security scan.** I added a Trivy filesystem scan and set `exit-code: 1`, so the pipeline **fails when vulnerabilities are found**. It failed, as it should.
3. **Fix the findings.** I downloaded the scanner's JSON report (`trivy-report.json`, uploaded as a workflow artifact), read it, and updated the vulnerable dependencies until the scan passed.
4. **Docker image to ECR.** A `BUILD_AND_PUBLISH` job builds the image from `Docker-files/app/Dockerfile` and pushes it to the ECR repository `vpro-image-app`.
5. **See it running.** An image in a registry cannot be opened in a browser, so I used **Terraform** to create the IAM roles and an **ECS Fargate** service that runs the image. The task gets a public IP, and I open the app at `http://<public-ip>:8080`.

## 3. The pipeline

```
push to GitHub
   │
   ▼
 Build ──▶ Testing   (Maven tests + Checkstyle)
   │
   └─────▶ Security_Scan   (Trivy, fails on findings, JSON report uploaded)
                 │
                 ▼
          BUILD_AND_PUBLISH   (Docker build, push to Amazon ECR, environment: production)
```

- **`needs`** makes jobs run in order, so an image is published only after the earlier jobs pass.
- **Artifacts** keep the WAR file and the Trivy report from each run.
- **An Environment** (`production`) holds the AWS credentials and region used by the publish job.

## 4. The infrastructure (Terraform, `terraform/iam`)

- A **GitHub OIDC provider** and a role that GitHub Actions can assume without stored keys (restricted to this repository and the `production` environment).
- **ECS roles**: a task execution role (pull from ECR, write logs) and a task role with no AWS permissions.
- **A Fargate cluster `vprofile-cluster`**, task definition, service `vprofile-service`, CloudWatch log group `/ecs/vprofile-demo`, and a security group.
- **One demo task** that runs the app, a seeded MySQL image, RabbitMQ and Memcached together. A small init container creates RabbitMQ's Erlang cookie with the right owner and permissions.
- **`provisioner-permissions.json`**: the IAM policy that the Terraform user needs, scoped to `vprofile-*` roles and to `us-east-1`.

## 5. How to run it

1. Push to `main`. The workflow builds, tests, scans and publishes the app image to ECR.
2. Build and push the database image (it includes the seed SQL) as described in `terraform/iam/README.md`.
3. Create the infrastructure:
   ```bash
   cd terraform/iam
   terraform init
   terraform plan
   terraform apply
   ```
4. In the AWS console open **ECS → Clusters → vprofile-cluster → Services → vprofile-service → Tasks**, open the running task, and copy its **Public IP**.
5. Browse to `http://<public-ip>:8080`.

## 6. Problems I hit and how I fixed them

| Problem | Cause and fix |
|---|---|
| `Unable to resolve action aquasecurity/setup-trivy@v0.2.1` | An old Trivy action depends on a tag that was removed. Fix: update to a newer `trivy-action` version. |
| Pipeline failed on the Trivy scan | `exit-code: 1` made the job fail on vulnerabilities. Fix: read `trivy-report.json` and update the vulnerable dependencies. |
| Docker build failed (runs #10 to #13) | The `pom.xml` referenced a Jetty Maven plugin artifact that was not available. Fix: correct the `pom.xml`. |
| RabbitMQ would not start on ECS | The Erlang cookie file had the wrong owner and permissions. Fix: an init container that creates it correctly. |
| App could not find its services on ECS | `appconfig-root.xml` used the Docker Compose hostnames. Fix: let ECS JVM settings override them. |
| `terraform apply` kept stopping on missing permissions | I added each missing action to the policy until Terraform could create everything. |

## 7. Cost and security notes

- **Cost:** a Fargate task bills every hour it runs. Run `terraform destroy` (in `terraform/iam`) when you finish, or set the service's desired count to 0.
- **Security:** the demo opens port 8080 to `0.0.0.0/0`. Set `allowed_ingress_cidr` to your own IP (`x.x.x.x/32`) before applying.
- **Credentials:** the workflow still uses long-lived AWS access keys. The Terraform already creates an OIDC role; switching the workflow to `role-to-assume` removes the stored keys.
- **Demo only:** MySQL and RabbitMQ keep their data in temporary task storage, so it is lost when ECS replaces the task.
- Never commit Terraform state or `.tfvars` files (they are in `.gitignore`).
- Screenshots show the AWS account ID. Crop or blur it before posting publicly.

## 8. What I learned
How GitHub Actions jobs, artifacts, secrets and environments fit together. How a security gate works and how to read a scan report. How to get from an image in a registry to a running service. How to write Terraform with least-privilege permissions. And how to read an error and fix it one step at a time.

## 9. Next improvements
Switch the workflow to the OIDC role (no stored keys), deploy to ECS from the workflow (push the database image and update the service), add an Application Load Balancer with HTTPS, and move MySQL to Amazon RDS.
