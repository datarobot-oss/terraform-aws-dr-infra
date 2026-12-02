data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}
data "aws_availability_zones" "available" {
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

resource "aws_ebs_encryption_by_default" "this" {
  count   = var.ebs_encryption_by_default ? 1 : 0
  enabled = true
}


################################################################################
# Network
################################################################################

data "aws_vpc" "existing" {
  count = var.existing_vpc_id != null ? 1 : 0
  id    = var.existing_vpc_id
}

locals {
  azs      = slice(data.aws_availability_zones.available.names, 0, var.availability_zones)
  multi_az = var.availability_zones > 1

  private_subnet_cidrs  = [for k, v in local.azs : cidrsubnet(var.network_address_space, 4, k)]      # /20 EKS nodes
  public_subnet_cidrs   = [for k, v in local.azs : cidrsubnet(var.network_address_space, 8, k + 48)] # /24 ALB + NAT
  intra_subnet_cidrs    = [for k, v in local.azs : cidrsubnet(var.network_address_space, 8, k + 52)] # /24 PCS
  firewall_subnet_cidrs = [for k, v in local.azs : cidrsubnet(var.network_address_space, 8, k + 56)] # /24 Firewall

  vpc_id   = var.existing_vpc_id != null ? var.existing_vpc_id : try(module.network[0].vpc_id, null)
  vpc_cidr = try(data.aws_vpc.existing[0].cidr_block, var.network_address_space)
}

module "network" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"
  count   = var.create_network && var.existing_vpc_id == null ? 1 : 0

  name = var.name
  cidr = var.network_address_space

  azs             = local.azs
  private_subnets = local.private_subnet_cidrs
  # When using network firewall, manage public subnets manually to control routing
  public_subnets = var.network_firewall ? [] : local.public_subnet_cidrs
  intra_subnets  = local.intra_subnet_cidrs

  enable_nat_gateway     = !var.network_firewall
  one_nat_gateway_per_az = true

  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
  }

  tags = var.tags
}

module "flow_log" {
  source  = "terraform-aws-modules/vpc/aws//modules/flow-log"
  version = "~> 6.0"
  count   = var.network_enable_vpc_flow_logs ? 1 : 0

  name   = var.name
  vpc_id = local.vpc_id

  cloudwatch_log_group_use_name_prefix   = false
  cloudwatch_log_group_retention_in_days = var.network_vpc_flow_log_retention

  tags = var.tags
}

module "network_firewall" {
  source = "./modules/network-firewall"
  count  = var.network_firewall ? 1 : 0

  name                    = var.name
  azs                     = local.azs
  vpc_id                  = local.vpc_id
  firewall_subnet_cidrs   = local.firewall_subnet_cidrs
  public_subnet_cidrs     = local.public_subnet_cidrs
  private_route_table_ids = module.network[0].private_route_table_ids

  delete_protection                         = var.network_firewall_delete_protection
  subnet_change_protection                  = var.network_firewall_subnet_change_protection
  create_logging_configuration              = var.network_firewall_create_logging_configuration
  alert_log_retention                       = var.network_firewall_alert_log_retention
  flow_log_retention                        = var.network_firewall_flow_log_retention
  policy_stateless_default_actions          = var.network_firewall_policy_stateless_default_actions
  policy_stateless_fragment_default_actions = var.network_firewall_policy_stateless_fragment_default_actions
  policy_stateless_rule_group_reference     = var.network_firewall_policy_stateless_rule_group_reference
  policy_stateful_rule_group_reference      = var.network_firewall_policy_stateful_rule_group_reference

  tags = var.tags
}

locals {
  # endpoints keyed by `key`, falling back to service / service_name
  network_endpoints = { for endpoint in var.network_endpoints : coalesce(endpoint.key, endpoint.service, endpoint.service_name) => endpoint }
}

module "endpoints" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "~> 6.0"
  count   = length(var.network_endpoints) > 0 ? 1 : 0

  vpc_id                     = local.vpc_id
  create_security_group      = true
  security_group_name        = "${var.name}-endpoints"
  security_group_description = "VPC endpoint default security group"
  security_group_rules = {
    ingress_all_tcp = {
      description = "All TCP from VPC"
      from_port   = 0
      to_port     = 65535
      protocol    = "tcp"
      cidr_blocks = [local.vpc_cidr]
    }
  }

  endpoints = { for key, endpoint in local.network_endpoints :
    key => merge(
      {
        service             = endpoint.service
        service_name        = endpoint.service_name
        service_type        = endpoint.service_type
        subnet_ids          = endpoint.subnet_ids != null ? endpoint.subnet_ids : local.kubernetes_node_subnets
        route_table_ids     = try(module.network[0].private_route_table_ids, null)
        private_dns_enabled = endpoint.private_dns_enabled
      },
      endpoint.service_type == "Interface" && endpoint.private_dns_enabled ? {
        dns_options = {
          private_dns_only_for_inbound_resolver_endpoint = false
        }
      } : {}
    )
  }

  tags = var.tags
}

# custom_private_dns_zone for VPC endpoints
resource "aws_route53_zone" "endpoint" {
  for_each = { for key, endpoint in local.network_endpoints : key => endpoint if endpoint.custom_private_dns_zone != null }

  name = each.value.custom_private_dns_zone
  vpc {
    vpc_id = local.vpc_id
  }
  tags = var.tags
}

# custom_private_dns_name for VPC endpoints
resource "aws_route53_record" "endpoint" {
  for_each = { for key, endpoint in local.network_endpoints : key => endpoint if endpoint.custom_private_dns_zone != null }

  name    = each.value.custom_private_dns_name
  zone_id = aws_route53_zone.endpoint[each.key].id
  type    = each.value.custom_private_dns_type

  ttl     = each.value.custom_private_dns_alias ? null : each.value.custom_private_dns_ttl
  records = each.value.custom_private_dns_alias ? null : [module.endpoints[0].endpoints[each.key].dns_entry[0].dns_name]

  dynamic "alias" {
    for_each = each.value.custom_private_dns_alias ? [1] : []
    content {
      name                   = module.endpoints[0].endpoints[each.key].dns_entry[0].dns_name
      zone_id                = module.endpoints[0].endpoints[each.key].dns_entry[0].hosted_zone_id
      evaluate_target_health = false
    }
  }
}


################################################################################
# DNS
################################################################################

data "aws_route53_zone" "existing_public" {
  count   = var.existing_public_route53_zone_id != null ? 1 : 0
  zone_id = var.existing_public_route53_zone_id
}

data "aws_route53_zone" "existing_private" {
  count   = var.existing_private_route53_zone_id != null ? 1 : 0
  zone_id = var.existing_private_route53_zone_id
}

locals {
  public_zone_id           = var.existing_public_route53_zone_id != null ? var.existing_public_route53_zone_id : try(module.public_dns[0].id, null)
  public_zone_arn          = try(data.aws_route53_zone.existing_public[0].arn, module.public_dns[0].arn, null)
  public_zone_name_servers = try(data.aws_route53_zone.existing_public[0].name_servers, module.public_dns[0].name_servers, null)

  private_zone_id  = var.existing_private_route53_zone_id != null ? var.existing_private_route53_zone_id : try(module.private_dns[0].id, null)
  private_zone_arn = try(data.aws_route53_zone.existing_private[0].arn, module.private_dns[0].arn, null)

  create_public_zone  = var.existing_public_route53_zone_id == null && var.create_dns_zones
  create_private_zone = var.existing_private_route53_zone_id == null && var.create_dns_zones
  has_private_zone    = var.existing_private_route53_zone_id != null || local.create_private_zone
}

module "public_dns" {
  source  = "terraform-aws-modules/route53/aws"
  version = "~> 6.0"
  count   = local.create_public_zone ? 1 : 0

  name          = var.domain_name
  comment       = "${var.domain_name} public zone"
  force_destroy = var.dns_zones_force_destroy

  tags = var.tags
}

module "private_dns" {
  source  = "terraform-aws-modules/route53/aws"
  version = "~> 6.0"
  count   = local.create_private_zone ? 1 : 0

  name          = var.domain_name
  comment       = "${var.domain_name} private zone"
  force_destroy = var.dns_zones_force_destroy
  vpc = {
    this = {
      vpc_id = local.vpc_id
    }
  }

  tags = var.tags
}


################################################################################
# ACM
################################################################################

locals {
  acm_certificate_arn = var.existing_acm_certificate_arn != null ? var.existing_acm_certificate_arn : try(module.acm[0].acm_certificate_arn, null)
}

module "acm" {
  source  = "terraform-aws-modules/acm/aws"
  version = "~> 5.0" # 6.0 requires TF >= 1.10
  count   = var.create_acm_certificate && var.existing_acm_certificate_arn == null ? 1 : 0

  domain_name = var.domain_name
  zone_id     = local.public_zone_id

  subject_alternative_names = [
    var.domain_name,
    "*.${var.domain_name}"
  ]

  wait_for_validation = true
  validation_method   = "DNS"
  validation_timeout  = "10m"

  tags = var.tags
}


################################################################################
# Storage
################################################################################

locals {
  s3_bucket_id = var.existing_s3_bucket_id != null ? var.existing_s3_bucket_id : try(module.storage[0].s3_bucket_id, null)
}

module "storage" {
  source  = "terraform-aws-modules/s3-bucket/aws"
  version = "~> 5.0"
  count   = var.create_storage && var.existing_s3_bucket_id == null ? 1 : 0

  bucket_prefix = replace(var.name, "_", "-")
  force_destroy = var.storage_force_destroy

  attach_deny_insecure_transport_policy = true
  attach_require_latest_tls_policy      = true

  versioning                = var.storage_versioning
  lifecycle_rule            = var.storage_lifecycle_rule
  replication_configuration = var.storage_replication_configuration
  object_lock_enabled       = var.storage_object_lock_enabled
  object_lock_configuration = var.storage_object_lock_configuration

  # SSE-KMS when a key is supplied, otherwise leave the bucket on the S3 default (SSE-S3).
  server_side_encryption_configuration = var.s3_bucket_kms_key_arn != null ? {
    rule = {
      apply_server_side_encryption_by_default = {
        sse_algorithm     = "aws:kms"
        kms_master_key_id = var.s3_bucket_kms_key_arn
      }
      bucket_key_enabled = true
    }
  } : {}

  tags = var.tags
}


################################################################################
# Container Registry
################################################################################

locals {
  repository_prefix         = coalesce(var.container_registry_repo_prefix, var.name)
  emr_serverless_image_repo = "spark-batch-image"

  emr_serverless_repository_policy_statements = {
    emr_serverless_custom_image = {
      sid    = "EmrServerlessCustomImageSupport"
      effect = "Allow"
      actions = [
        "ecr:BatchGetImage",
        "ecr:DescribeImages",
        "ecr:GetDownloadUrlForLayer",
      ]
      principals = [{
        type        = "Service"
        identifiers = ["emr-serverless.amazonaws.com"]
      }]
      conditions = [{
        test     = "StringLike"
        variable = "aws:SourceArn"
        values   = ["arn:${data.aws_partition.current.partition}:emr-serverless:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:/applications/*"]
      }]
    }
  }
}

module "container_registry" {
  source   = "terraform-aws-modules/ecr/aws"
  version  = "~> 3.0"
  for_each = var.create_container_registry ? var.container_registry_repos : []

  repository_name                   = "${local.repository_prefix}/${each.key}"
  repository_read_write_access_arns = [local.app_role_arn]
  repository_image_scan_on_push     = var.container_registry_repos_scan_on_push
  repository_force_delete           = var.container_registry_repos_force_destroy
  create_lifecycle_policy           = false

  create_repository_policy     = var.container_registry_create_repository_policy || each.key == local.emr_serverless_image_repo
  attach_repository_policy     = var.container_registry_create_repository_policy || each.key == local.emr_serverless_image_repo
  repository_policy_statements = each.key == local.emr_serverless_image_repo ? local.emr_serverless_repository_policy_statements : null

  tags = var.tags
}


################################################################################
# Pull-Through Cache
################################################################################

resource "aws_secretsmanager_secret" "pull_through_cache" {
  count = var.create_pull_through_cache ? 1 : 0

  name                    = var.pull_through_cache_secret_name
  description             = "Docker Hub credentials for the ${var.pull_through_cache_repository_prefix} ECR pull through cache rule"
  recovery_window_in_days = var.pull_through_cache_secret_recovery_window_in_days

  tags = var.tags
}

resource "aws_secretsmanager_secret_version" "pull_through_cache" {
  count = var.create_pull_through_cache ? 1 : 0

  secret_id = aws_secretsmanager_secret.pull_through_cache[0].id
  secret_string = jsonencode({
    username    = var.pull_through_cache_dockerhub_username
    accessToken = var.pull_through_cache_dockerhub_access_token
  })

  lifecycle {
    precondition {
      condition     = var.pull_through_cache_dockerhub_username != null && var.pull_through_cache_dockerhub_access_token != null
      error_message = "pull_through_cache_dockerhub_username and pull_through_cache_dockerhub_access_token are required when create_pull_through_cache is true."
    }
  }
}

resource "aws_ecr_pull_through_cache_rule" "this" {
  count = var.create_pull_through_cache ? 1 : 0

  ecr_repository_prefix = var.pull_through_cache_repository_prefix
  upstream_registry_url = "registry-1.docker.io"
  credential_arn        = aws_secretsmanager_secret.pull_through_cache[0].arn

  depends_on = [aws_secretsmanager_secret_version.pull_through_cache]
}

resource "aws_ecr_repository_creation_template" "pull_through_cache" {
  count = var.create_pull_through_cache && var.pull_through_cache_expiration_days != null ? 1 : 0

  prefix               = var.pull_through_cache_repository_prefix
  description          = "Repositories created by the ${var.pull_through_cache_repository_prefix} pull through cache rule"
  applied_for          = ["PULL_THROUGH_CACHE"]
  image_tag_mutability = "MUTABLE"

  lifecycle_policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Expire cached images"
      selection = {
        tagStatus   = "any"
        countType   = "sinceImagePushed"
        countUnit   = "days"
        countNumber = var.pull_through_cache_expiration_days
      }
      action = {
        type = "expire"
      }
    }]
  })
}

# AmazonEC2ContainerRegistryReadOnly on the nodes lacks the actions the first pull through the cache needs
resource "aws_iam_policy" "pull_through_cache" {
  count = var.create_pull_through_cache ? 1 : 0

  name        = "${var.name}-ecr-pull-through-cache"
  description = "Allow pulling images through the ${var.pull_through_cache_repository_prefix} ECR pull through cache rule"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid    = "ECRPullThroughCache"
      Effect = "Allow"
      Action = [
        "ecr:BatchImportUpstreamImage",
        "ecr:CreateRepository",
      ]
      Resource = "arn:${data.aws_partition.current.partition}:ecr:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:repository/${var.pull_through_cache_repository_prefix}/*"
    }]
  })

  tags = var.tags
}

locals {
  pull_through_cache_node_policies = { for k, v in { ecrPullThroughCache = try(aws_iam_policy.pull_through_cache[0].arn, null) } : k => v if var.create_pull_through_cache }
}


################################################################################
# Kubernetes
################################################################################

data "aws_eks_cluster" "existing" {
  count = var.existing_eks_cluster_name != null ? 1 : 0
  name  = var.existing_eks_cluster_name
}

locals {
  eks_cluster_name        = try(data.aws_eks_cluster.existing[0].name, module.kubernetes[0].cluster_name, null)
  eks_cluster_ca_data     = try(data.aws_eks_cluster.existing[0].certificate_authority[0].data, module.kubernetes[0].cluster_certificate_authority_data, "")
  eks_cluster_endpoint    = try(data.aws_eks_cluster.existing[0].endpoint, module.kubernetes[0].cluster_endpoint, "")
  eks_oidc_issuer_url     = try(data.aws_eks_cluster.existing[0].identity[0].oidc[0].issuer, module.kubernetes[0].cluster_oidc_issuer_url, null)
  kubernetes_node_subnets = var.existing_kubernetes_node_subnets != null ? var.existing_kubernetes_node_subnets : try(module.network[0].private_subnets, null)

  # If scaling from zero is enabled, create a node group in each AZ and name as <name>-<node_group>-<az>.
  # Otherwise, just rename the node group as <name>-<node_group>
  kubernetes_node_groups = var.create_kubernetes_cluster && var.kubernetes_node_groups_scale_from_zero ? merge([
    for az in local.azs : {
      for k, v in var.kubernetes_node_groups : "${var.name}-${k}-${az}" => merge(
        {
          subnet_ids = [element(local.kubernetes_node_subnets, index(local.azs, az))]
        },
        v,
        {
          iam_role_additional_policies = merge(coalesce(try(v.iam_role_additional_policies, null), {}), local.pull_through_cache_node_policies)
        }
      )
    }
    ]...) : { for k, v in var.kubernetes_node_groups : "${var.name}-${k}" => merge(
    {
      subnet_ids = null
    },
    v,
    {
      iam_role_additional_policies = merge(coalesce(try(v.iam_role_additional_policies, null), {}), local.pull_through_cache_node_policies)
    }
  ) }
}

module "kubernetes" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 21.0"
  count   = var.create_kubernetes_cluster && var.existing_eks_cluster_name == null ? 1 : 0

  name                         = var.name
  kubernetes_version           = var.kubernetes_cluster_version
  enable_irsa                  = var.kubernetes_enable_irsa
  encryption_config            = var.kubernetes_cluster_encryption_config
  enable_auto_mode_custom_tags = var.kubernetes_enable_auto_mode_custom_tags

  create_iam_role               = var.kubernetes_iam_role_arn == null
  iam_role_arn                  = var.kubernetes_iam_role_arn
  iam_role_name                 = var.kubernetes_iam_role_name
  iam_role_use_name_prefix      = var.kubernetes_iam_role_use_name_prefix
  iam_role_permissions_boundary = var.kubernetes_iam_role_permissions_boundary

  authentication_mode                      = var.kubernetes_authentication_mode
  enable_cluster_creator_admin_permissions = var.kubernetes_enable_cluster_creator_admin_permissions
  access_entries                           = var.kubernetes_cluster_access_entries

  vpc_id     = local.vpc_id
  subnet_ids = local.kubernetes_node_subnets

  endpoint_public_access       = var.kubernetes_cluster_endpoint_public_access
  endpoint_public_access_cidrs = var.kubernetes_cluster_endpoint_public_access_cidrs

  security_group_additional_rules = length(var.kubernetes_cluster_endpoint_private_access_cidrs) > 0 ? {
    ingress_custom_https = {
      description = "Custom hosts to control plane"
      protocol    = "tcp"
      from_port   = 443
      to_port     = 443
      type        = "ingress"
      cidr_blocks = var.kubernetes_cluster_endpoint_private_access_cidrs
    }
  } : {}

  addons = var.kubernetes_cluster_addons

  node_security_group_additional_rules         = var.kubernetes_node_security_group_additional_rules
  node_security_group_enable_recommended_rules = var.kubernetes_node_security_group_enable_recommended_rules

  eks_managed_node_groups = local.kubernetes_node_groups

  tags = var.tags
}

locals {
  # ASG tags for scaling to and from 0
  # represented as a tuple of objects in the form [{node_group, tag_key, tag_value}]
  node_group_asg_tags = var.create_kubernetes_cluster && var.kubernetes_node_groups_scale_from_zero ? flatten([
    for node_group_name, node_group_values in local.kubernetes_node_groups : concat(
      # Labels
      [
        for label_key, label_value in try(node_group_values.labels, {}) : {
          node_group = node_group_name
          tag_key    = "k8s.io/cluster-autoscaler/node-template/label/${label_key}"
          tag_value  = label_value
        }
      ],
      # Taints
      [
        for taint_key, taint_value in try(node_group_values.taints, {}) : {
          node_group = node_group_name
          tag_key    = "k8s.io/cluster-autoscaler/node-template/taint/${taint_value.key}"
          tag_value  = "${taint_value.value}:${taint_value.effect}"
        }
      ],
      # Ephemeral storage
      try(node_group_values.block_device_mappings, null) != null ? [
        {
          node_group = node_group_name
          tag_key    = "k8s.io/cluster-autoscaler/node-template/resources/ephemeral-storage"
          tag_value  = "${sum([for bdm_key, bdm in node_group_values.block_device_mappings : try(bdm.ebs.volume_size, 0)])}Gi"
        }
      ] : [],
      # Topology zone
      [
        {
          node_group = node_group_name
          tag_key    = "k8s.io/cluster-autoscaler/node-template/label/topology.kubernetes.io/zone"
          tag_value  = element(local.azs, index(local.kubernetes_node_subnets, node_group_values.subnet_ids[0]))
        }
      ],
    )
  ]) : []
}

resource "aws_autoscaling_group_tag" "this" {
  for_each = var.create_kubernetes_cluster && var.existing_eks_cluster_name == null ? { for i, asg_tag in local.node_group_asg_tags : i => asg_tag } : {}

  autoscaling_group_name = module.kubernetes[0].eks_managed_node_groups[each.value.node_group].node_group_autoscaling_group_names[0]

  tag {
    key   = each.value.tag_key
    value = each.value.tag_value

    propagate_at_launch = true
  }
}


################################################################################
# App Identity
################################################################################

locals {
  app_role_arn = var.existing_app_role_arn != null ? var.existing_app_role_arn : try(module.app_identity[0].arn, null)

  # Allow the application to use the customer managed keys protecting the S3 storage bucket and any additional buckets.
  app_s3_kms_key_arns = concat(
    var.s3_bucket_kms_key_arn != null ? [var.s3_bucket_kms_key_arn] : [],
    var.app_identity_additional_kms_key_arns
  )
  app_s3_kms_inline_policy = length(local.app_s3_kms_key_arns) > 0 ? {
    s3BucketKms = {
      actions = [
        "kms:Encrypt",
        "kms:Decrypt",
        "kms:ReEncrypt*",
        "kms:GenerateDataKey*",
        "kms:DescribeKey"
      ]
      resources = local.app_s3_kms_key_arns
    }
  } : {}
}

module "app_identity" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role"
  version = "~> 6.0"
  count   = var.create_app_identity ? 1 : 0

  name            = coalesce(var.app_identity_name, "${var.name}-app-irsa")
  use_name_prefix = false

  # trust
  enable_oidc            = true
  oidc_provider_urls     = [local.eks_oidc_issuer_url]
  oidc_wildcard_subjects = ["system:serviceaccount:${var.datarobot_namespace}:*"]
  oidc_audiences         = ["sts.amazonaws.com"]
  trust_policy_permissions = {
    emr = {
      actions = ["sts:AssumeRole"]
      principals = [{
        type        = "Service"
        identifiers = ["emr-serverless.amazonaws.com"]
      }]
    }
  }

  # managed policies
  policies = {
    ecr = "arn:${data.aws_partition.current.id}:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser"
  }

  # inline policies
  create_inline_policy = true
  inline_policy_permissions = merge({
    s3bucket = {
      actions = [
        "s3:DeleteObject",
        "s3:Get*",
        "s3:PutObject",
        "s3:ReplicateDelete",
        "s3:ListMultipartUploadParts"
      ]
      resources = flatten([
        for bucket in concat([local.s3_bucket_id], var.app_identity_additional_s3_buckets) : [
          "arn:${data.aws_partition.current.id}:s3:::${bucket}",
          "arn:${data.aws_partition.current.id}:s3:::${bucket}/*"
        ]
      ])
    }
    s3list = {
      actions = [
        "s3:ListBucket",
        "s3:ListBucketVersions",
        "s3:ListAllMyBuckets"
      ]
      resources = ["arn:${data.aws_partition.current.id}:s3:::*"]
    }
    sts = {
      actions = [
        "sts:AssumeRole"
      ]
      resources = ["arn:${data.aws_partition.current.id}:iam::${data.aws_caller_identity.current.account_id}:role/*"]
    }
    ecrBatchDelete = {
      actions = [
        "ecr:BatchDeleteImage",
        "ecr:CreateRepository",
        "ecr:BatchImportUpstreamImage",
        "ecr:BatchGetImage",
      ]
      resources = ["*"]
    }
    # Spark batch jobs run on EMR Serverless, which the role is already trusted
    # to assume via trust_policy_permissions.emr above.
    EMRServerlessActions = {
      actions = [
        "iam:CreateServiceLinkedRole",
        "emr-serverless:TagResource",
        "emr-serverless:CreateApplication",
        "emr-serverless:UpdateApplication",
        "emr-serverless:DeleteApplication",
        "emr-serverless:ListApplications",
        "emr-serverless:GetApplication",
        "emr-serverless:StartApplication",
        "emr-serverless:StopApplication",
        "emr-serverless:StartJobRun",
        "emr-serverless:CancelJobRun",
        "emr-serverless:ListJobRuns",
        "emr-serverless:GetJobRun"
      ]
      resources = ["*"]
    }
    AllowEMRToCreateNetworkInterface = {
      actions   = ["ec2:CreateNetworkInterface"]
      resources = ["arn:${data.aws_partition.current.id}:ec2:*:*:*"]
    }
    PassRoleToEMR = {
      actions   = ["iam:PassRole"]
      resources = ["*"]
      condition = [{
        test     = "StringLike"
        variable = "iam:PassedToService"
        values   = ["emr-serverless.amazonaws.com"]
      }]
    }
    ReadAccessForEMRSamples = {
      actions = [
        "s3:GetObject",
        "s3:ListBucket"
      ]
      resources = [
        "arn:${data.aws_partition.current.id}:s3:::*.elasticmapreduce",
        "arn:${data.aws_partition.current.id}:s3:::*.elasticmapreduce/*"
      ]
    }
    GlueCreateAndReadDataCatalog = {
      actions = [
        "glue:GetDatabase",
        "glue:CreateDatabase",
        "glue:GetDataBases",
        "glue:CreateTable",
        "glue:GetTable",
        "glue:UpdateTable",
        "glue:DeleteTable",
        "glue:GetTables",
        "glue:GetPartition",
        "glue:GetPartitions",
        "glue:CreatePartition",
        "glue:BatchCreatePartition",
        "glue:GetUserDefinedFunctions"
      ]
      resources = ["*"]
    }
  }, local.app_s3_kms_inline_policy)

  tags = var.tags
}

module "genai_identity" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role"
  version = "~> 6.0"
  count   = var.create_app_identity ? 1 : 0

  name            = "${var.name}-genai"
  use_name_prefix = false

  trust_policy_permissions = {
    app = {
      actions = ["sts:AssumeRole"]
      principals = [{
        type        = "AWS"
        identifiers = [local.app_role_arn]
      }]
    }
  }

  create_inline_policy = true
  inline_policy_permissions = {
    bedrock = {
      actions = [
        "bedrock:InvokeModel",
        "bedrock:InvokeModelWithResponseStream",
        "bedrock:ListFoundationModels"
      ]
      resources = ["*"]
    }
  }
}


################################################################################
# PostgreSQL
################################################################################

locals {
  postgres_name    = coalesce(var.postgres_name, "${var.name}-postgres")
  postgres_subnets = var.existing_postgres_subnets != null ? var.existing_postgres_subnets : try(module.network[0].intra_subnets, null)
}

module "postgres" {
  source = "./modules/postgres"
  count  = var.create_postgres ? 1 : 0

  name                         = local.postgres_name
  vpc_id                       = local.vpc_id
  subnets                      = local.postgres_subnets
  subnet_group_name            = var.postgres_subnet_group_name
  subnet_group_use_name_prefix = var.postgres_subnet_group_use_name_prefix
  multi_az                     = local.multi_az
  ingress_cidr_blocks          = concat([local.vpc_cidr], var.postgres_additional_ingress_cidr_blocks)
  egress_with_cidr_blocks      = var.postgres_egress_with_cidr_blocks
  password_constraints         = var.password_constraints

  postgres_engine_version                   = var.postgres_engine_version
  postgres_allow_major_version_upgrade      = var.postgres_allow_major_version_upgrade
  postgres_family                           = var.postgres_family
  postgres_instance_class                   = var.postgres_instance_class
  postgres_allocated_storage                = var.postgres_allocated_storage
  postgres_max_allocated_storage            = var.postgres_max_allocated_storage
  postgres_backup_retention_period          = var.postgres_backup_retention_period
  postgres_skip_final_snapshot              = var.postgres_skip_final_snapshot
  postgres_final_snapshot_identifier_prefix = var.postgres_final_snapshot_identifier_prefix
  postgres_deletion_protection              = var.postgres_deletion_protection
  postgres_parameters                       = var.postgres_parameters
  postgres_apply_immediately                = var.postgres_apply_immediately

  create_route53_cname_record = local.has_private_zone && var.postgres_create_route53_cname_record
  route_53_zone_id            = local.private_zone_id

  tags = var.tags
}


################################################################################
# Redis
################################################################################

locals {
  redis_name    = coalesce(var.redis_name, "${var.name}-redis")
  redis_subnets = var.existing_redis_subnets != null ? var.existing_redis_subnets : try(module.network[0].intra_subnets, null)
}

module "redis" {
  source = "./modules/redis"
  count  = var.create_redis ? 1 : 0

  name                 = local.redis_name
  vpc_id               = local.vpc_id
  vpc_cidr             = local.vpc_cidr
  subnets              = local.redis_subnets
  subnet_group_name    = var.redis_subnet_group_name
  multi_az             = local.multi_az
  password_constraints = var.password_constraints

  redis_engine_version     = var.redis_engine_version
  redis_node_type          = var.redis_node_type
  redis_snapshot_retention = var.redis_snapshot_retention
  replicas_per_node_group  = var.redis_replicas_per_node_group

  tags = var.tags
}


################################################################################
# MongoDB
################################################################################

provider "mongodbatlas" {
  public_key  = var.mongodb_atlas_public_key
  private_key = var.mongodb_atlas_private_key
}

locals {
  mongodb_name    = coalesce(var.mongodb_name, "${var.name}-sts")
  mongodb_subnets = var.existing_mongodb_subnets != null ? var.existing_mongodb_subnets : try(module.network[0].private_subnets, null)
}

module "mongodb" {
  source = "./modules/mongodb"
  count  = var.create_mongodb ? 1 : 0

  name                 = local.mongodb_name
  vpc_id               = local.vpc_id
  vpc_cidr             = local.vpc_cidr
  subnets              = local.mongodb_subnets
  password_constraints = var.password_constraints

  mongodb_version                     = var.mongodb_version
  atlas_org_id                        = var.mongodb_atlas_org_id
  termination_protection_enabled      = var.mongodb_termination_protection_enabled
  db_audit_enable                     = var.mongodb_audit_enable
  atlas_auto_scaling_disk_gb_enabled  = var.mongodb_atlas_auto_scaling_disk_gb_enabled
  atlas_disk_size                     = var.mongodb_atlas_disk_size
  atlas_instance_type                 = var.mongodb_atlas_instance_type
  enable_mongoatlas_autoscaling       = var.mongodb_enable_mongoatlas_autoscaling
  atlas_autoscaling_min_instance_size = var.mongodb_atlas_autoscaling_min_instance_size
  atlas_autoscaling_max_instance_size = var.mongodb_atlas_autoscaling_max_instance_size
  mongodb_admin_username              = var.mongodb_admin_username
  mongodb_admin_arns                  = var.mongodb_admin_arns
  enable_slack_alerts                 = var.mongodb_enable_slack_alerts
  slack_api_token                     = var.mongodb_slack_api_token
  slack_notification_channel          = var.mongodb_slack_notification_channel
  backup_schedule                     = var.mongodb_backup_schedule

  tags = var.tags
}


################################################################################
# RabbitMQ
################################################################################

locals {
  rabbitmq_subnets = var.existing_rabbitmq_subnets != null ? var.existing_rabbitmq_subnets : try(module.network[0].intra_subnets, null)
}

module "rabbitmq" {
  source = "./modules/rabbitmq"
  count  = var.create_rabbitmq ? 1 : 0

  name                       = var.name
  vpc_id                     = local.vpc_id
  vpc_cidr                   = local.vpc_cidr
  subnets                    = local.rabbitmq_subnets
  multi_az                   = local.multi_az
  engine_version             = var.rabbitmq_engine_version
  auto_minor_version_upgrade = var.rabbitmq_auto_minor_version_upgrade
  host_instance_type         = var.rabbitmq_instance_type
  authentication_strategy    = var.rabbitmq_authentication_strategy
  username                   = var.rabbitmq_username
  log                        = var.rabbitmq_enable_cloudwatch_logs
  log_retention              = var.rabbitmq_cloudwatch_log_group_retention_in_days

  tags = var.tags
}

################################################################################
# Private Link Service
################################################################################

locals {
  load_balancer_arns = [try(data.aws_lb.existing[0].arn, module.ingress_nginx[0].load_balancer_arn, null)]
}

data "aws_lb" "existing" {
  count = var.create_ingress_vpce_service && var.existing_ingress_lb_arn != null ? 1 : 0
  arn   = var.existing_ingress_lb_arn
}

module "private_link_service" {
  source = "./modules/private-link-service"
  count  = var.create_ingress_vpce_service ? 1 : 0

  eks_cluster_name                = local.eks_cluster_name
  vpce_service_allowed_principals = var.ingress_vpce_service_allowed_principals
  vpce_service_private_dns_name   = var.application_dns_name
  ingress_lb_arns                 = local.load_balancer_arns
  route53_zone_id                 = local.public_zone_id

  tags = var.tags

}

################################################################################
# Helm Charts
################################################################################

data "aws_eks_cluster_auth" "this" {
  count = var.create_kubernetes_cluster || var.existing_eks_cluster_name != null ? 1 : 0

  name = local.eks_cluster_name
}

provider "helm" {
  kubernetes = {
    host                   = local.eks_cluster_endpoint
    cluster_ca_certificate = base64decode(try(local.eks_cluster_ca_data, ""))
    token                  = try(data.aws_eks_cluster_auth.this[0].token, "")
  }
}

provider "kubectl" {
  host                   = local.eks_cluster_endpoint
  cluster_ca_certificate = base64decode(try(local.eks_cluster_ca_data, ""))
  token                  = try(data.aws_eks_cluster_auth.this[0].token, "")
  load_config_file       = false
}

module "aws_load_balancer_controller" {
  source = "./modules/aws-load-balancer-controller"
  count  = var.install_helm_charts && var.aws_load_balancer_controller ? 1 : 0

  kubernetes_cluster_name = local.eks_cluster_name
  vpc_id                  = local.vpc_id

  chart_version    = var.aws_load_balancer_controller_version
  values_overrides = var.aws_load_balancer_controller_values_overrides

  tags = var.tags

  # race condition with coredns
  depends_on = [module.kubernetes[0].cluster_addons]
}

module "cluster_autoscaler" {
  source = "./modules/cluster-autoscaler"
  count  = var.install_helm_charts && var.cluster_autoscaler ? 1 : 0

  kubernetes_cluster_name = local.eks_cluster_name

  chart_version    = var.cluster_autoscaler_version
  values_overrides = var.cluster_autoscaler_values_overrides

  tags = var.tags

  depends_on = [module.aws_load_balancer_controller]
}

module "descheduler" {
  source = "./modules/descheduler"
  count  = var.install_helm_charts && var.descheduler ? 1 : 0

  chart_version    = var.descheduler_version
  values_overrides = var.descheduler_values_overrides
}

module "aws_ebs_csi_driver" {
  source = "./modules/aws-ebs-csi-driver"
  count  = var.install_helm_charts && var.aws_ebs_csi_driver ? 1 : 0

  kubernetes_cluster_name = local.eks_cluster_name

  chart_version    = var.aws_ebs_csi_driver_version
  values_overrides = var.aws_ebs_csi_driver_values_overrides

  tags = var.tags
}

module "ingress_nginx" {
  source = "./modules/ingress-nginx"
  count  = var.install_helm_charts && var.ingress_nginx ? 1 : 0

  internet_facing_ingress_lb = var.internet_facing_ingress_lb
  eks_cluster_name           = local.eks_cluster_name
  acm_certificate_arn        = var.ingress_nginx_use_acm_cert ? local.acm_certificate_arn : null

  chart_version    = var.ingress_nginx_version
  values_overrides = var.ingress_nginx_values_overrides

  tags = var.tags

  depends_on = [module.aws_load_balancer_controller]
}

module "cert_manager" {
  source = "./modules/cert-manager"
  count  = var.install_helm_charts && var.cert_manager ? 1 : 0

  kubernetes_cluster_name                  = local.eks_cluster_name
  route53_zone_arn                         = local.public_zone_arn
  letsencrypt_clusterissuers               = var.cert_manager_letsencrypt_clusterissuers
  letsencrypt_clusterissuers_email_address = var.cert_manager_letsencrypt_email_address

  chart_version    = var.cert_manager_version
  values_overrides = var.cert_manager_values_overrides

  tags = var.tags

  depends_on = [module.aws_load_balancer_controller]
}

module "external_dns" {
  source = "./modules/external-dns"
  count  = var.install_helm_charts && var.external_dns ? 1 : 0

  kubernetes_cluster_name = local.eks_cluster_name
  route53_zone_id         = var.internet_facing_ingress_lb ? local.public_zone_id : local.private_zone_id

  chart_version    = var.external_dns_version
  values_overrides = var.external_dns_values_overrides

  tags = var.tags

  depends_on = [module.aws_load_balancer_controller]
}

module "external_secrets" {
  source = "./modules/external-secrets"
  count  = var.install_helm_charts && var.external_secrets ? 1 : 0

  kubernetes_cluster_name = local.eks_cluster_name
  secrets_manager_arns    = var.external_secrets_secrets_manager_arns

  chart_version    = var.external_secrets_version
  values_overrides = var.external_secrets_values_overrides

  tags = var.tags

  depends_on = [module.aws_load_balancer_controller]
}

module "nvidia_gpu_operator" {
  source = "./modules/nvidia-gpu-operator"
  count  = var.install_helm_charts && var.nvidia_gpu_operator ? 1 : 0

  chart_version    = var.nvidia_gpu_operator_version
  values_overrides = var.nvidia_gpu_operator_values_overrides
}

module "metrics_server" {
  source = "./modules/metrics-server"
  count  = var.install_helm_charts && var.metrics_server ? 1 : 0

  chart_version    = var.metrics_server_version
  values_overrides = var.metrics_server_values_overrides

  depends_on = [module.aws_load_balancer_controller]
}

module "cilium" {
  source = "./modules/cilium"
  count  = var.install_helm_charts && var.cilium ? 1 : 0

  chart_version    = var.cilium_version
  values_overrides = var.cilium_values_overrides
}

module "kyverno" {
  source = "./modules/kyverno"
  count  = var.install_helm_charts && var.kyverno ? 1 : 0

  partition        = data.aws_partition.current.partition
  eks_cluster_name = local.eks_cluster_name

  chart_version                    = var.kyverno_version
  values_overrides                 = var.kyverno_values_overrides
  install_policies                 = var.kyverno_policies
  policies_chart_version           = var.kyverno_policies_version
  policies_values_overrides        = var.kyverno_policies_values_overrides
  notation_aws                     = var.kyverno_notation_aws
  notation_aws_chart_version       = var.kyverno_notation_aws_version
  notation_aws_values_overrides    = var.kyverno_notation_aws_values_overrides
  notation_aws_signer_profile_arn  = var.kyverno_notation_aws_signer_profile_arn
  policy_validation_failure_action = var.kyverno_policy_validation_failure_action
  policy_failure_policy            = var.kyverno_policy_failure_policy

  depends_on = [module.aws_load_balancer_controller]
}

################################################################################
# Observability
################################################################################

module "observability" {
  source = "./modules/observability"
  count  = var.create_observability ? 1 : 0

  name = var.name

  kubernetes_iam_role_name = module.kubernetes[0].cluster_iam_role_name

  tags = var.tags

  depends_on = [module.kubernetes]
}
