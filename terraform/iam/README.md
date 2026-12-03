# IAM for Vprofile ECR and ECS

This Terraform configuration creates:

- A GitHub Actions OIDC provider and a repository/environment-restricted role.
- Permission for that role to push to `vpro-image-app` and update the named ECS service.
- ECS task execution and task roles. The task execution role uses the standard AWS managed policy for ECR image pulls and CloudWatch logging; the application task role has no AWS API permissions.
- A Fargate cluster, task definition, service, CloudWatch log group, and security group in the default VPC. The demo task runs the app, the seeded MySQL image, RabbitMQ, and Memcached together.

The defaults match the account, region, repository, GitHub repository, and `production` environment currently shown in this project. Override them with `-var` or a `*.tfvars` file if those values differ. The app and database image tags default to `latest` and `db-latest`. The service exposes port 8080 to `0.0.0.0/0` by default; set `allowed_ingress_cidr` to your public IP in CIDR form (for example `203.0.113.10/32`) before applying when possible.

This is a learning/demo deployment. MySQL and RabbitMQ use Fargate task storage, so their data can reset when ECS replaces the task. The task runs a short initialization container to create RabbitMQ's Erlang cookie with the correct owner and restrictive file permissions before RabbitMQ starts. The app image must be rebuilt after the `appconfig-root.xml` change, which lets ECS JVM settings override the local Docker Compose hostnames.

## Apply

Before applying, build and push both images from the repository root. The database Dockerfile includes the seed SQL:

```powershell
$Registry = "378591035530.dkr.ecr.us-east-1.amazonaws.com"
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin $Registry
docker build -f Docker-files/app/Dockerfile -t "${Registry}/vpro-image-app:latest" .
docker push "${Registry}/vpro-image-app:latest"
docker build -f Docker-files/db/Dockerfile -t "${Registry}/vpro-image-app:db-latest" Docker-files/db
docker push "${Registry}/vpro-image-app:db-latest"
```

The AWS identity used for Terraform must have the permissions in [provisioner-permissions.json](provisioner-permissions.json). An administrator can create and attach this as a customer-managed policy to `vpro` (or use another suitably authorized identity).

Run from this directory with Terraform installed and those AWS credentials:

```powershell
terraform init
terraform plan
terraform apply
terraform output github_actions_role_arn
```

If the account already has the GitHub OIDC provider `https://token.actions.githubusercontent.com`, import it into this Terraform state before applying:

```powershell
terraform import aws_iam_openid_connect_provider.github arn:aws:iam::378591035530:oidc-provider/token.actions.githubusercontent.com
```

## Connect GitHub Actions

The existing workflow currently authenticates with long-lived access key secrets. To use the Terraform role, change its AWS credentials step to `role-to-assume: ${{ vars.AWS_ROLE_TO_ASSUME }}` and keep `aws-region: ${{ vars.AWS_REGION }}`. Set the repository variable `AWS_ROLE_TO_ASSUME` to the `github_actions_role_arn` output. The workflow needs `id-token: write` in its `permissions` block. The role trust is restricted to this repository's `production` GitHub Environment, so keep the publishing job assigned to that environment.

The task uses a public IP in the account's default VPC. After the service starts, open **ECS → Clusters → vprofile-cluster → Services → vprofile-service → Tasks**, select the running task, and open its **Public IP** at `http://<public-ip>:8080`. If the task stops, check its stopped reason and the `/ecs/vprofile-demo` CloudWatch log group.

The ECS deployment is separate from the GitHub workflow. The existing workflow only pushes the app image; it does not push the database image or update the ECS service. The Terraform-created GitHub role has ECR push and service update permissions for a future workflow deployment step.
