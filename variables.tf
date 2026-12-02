variable "name" {
  description = "Name to use as a prefix for created resources"
  type        = string
}

variable "domain_name" {
  description = "Name of the domain to use for the DataRobot application. If create_dns_zones is true then zones will be created for this domain. It is also used by ACM for DNS validation and as a domain filter by the external-dns helm chart."
  type        = string
  default     = ""
}

variable "availability_zones" {
  description = "Number of availability zones to deploy into"
  type        = number
  default     = 2
}

variable "password_constraints" {
  description = "Constraints to apply to any generated passwords"
  type = object({
    length           = number
    min_lower        = optional(number)
    min_numeric      = optional(number)
    min_upper        = optional(number)
    min_special      = optional(number, 0)
    special          = optional(bool)
    override_special = optional(string)
  })
  default = {
    length           = 32
    min_lower        = 1
    min_numeric      = 1
    min_upper        = 1
    override_special = "-"
  }
}

variable "tags" {
  description = "A map of tags to add to all created resources"
  type        = map(string)
  default = {
    managed-by = "terraform"
  }
}

variable "ebs_encryption_by_default" {
  description = "Enable EBS encryption by default for all new EBS volumes in the current region"
  type        = bool
  default     = false
}


################################################################################
# Network
################################################################################

variable "existing_vpc_id" {
  description = "ID of an existing VPC to use. When specified, other network variables are ignored."
  type        = string
  default     = null
}

variable "create_network" {
  description = "Create a new Virtual Private Cloud. Ignored if an existing existing_vpc_id is specified."
  type        = bool
  default     = true
}

variable "network_address_space" {
  description = "CIDR block to be used for the new VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "network_endpoints" {
  description = "A map of interface and/or gateway endpoints containing their properties and configurations. See https://github.com/terraform-aws-modules/terraform-aws-vpc/blob/master/modules/vpc-endpoints/variables.tf#L19 for available options. If `private_dns_enabled` is `false`, `custom_private_dns_name` and `custom_private_dns_zone` can be used to create a private DNS record for the endpoint. Endpoints are keyed by `key` if set, otherwise by `service` / `service_name`; set `key` to create more than one endpoint for the same service (e.g. separate endpoints with different custom private DNS zones)."
  type = list(object({
    key                      = optional(string)
    service                  = optional(string)
    service_name             = optional(string)
    service_type             = optional(string, "Interface")
    private_dns_enabled      = optional(bool, true)
    custom_private_dns_zone  = optional(string)
    custom_private_dns_name  = optional(string)
    custom_private_dns_type  = optional(string, "CNAME")
    custom_private_dns_ttl   = optional(number, 60)
    custom_private_dns_alias = optional(bool, false)
    subnet_ids               = optional(list(string))
  }))
  default = [
    {
      service      = "s3" # S3 / ECR container layers
      service_type = "Gateway"
    },
    {
      service = "ec2" # Managed node groups
    },
    {
      service = "ecr.api" # ECR
    },
    {
      service = "ecr.dkr" # ECR
    },
    {
      service = "logs" # CloudWatch
    },
    {
      service = "sts" # IRSA
    },
    {
      service = "elasticloadbalancing" # AWS Load Balancer Controller
    },
    {
      service = "autoscaling" # Cluster Autoscaler
    },
    {
      service = "secretsmanager" # External Secrets Operator
    },
    {
      service = "route53resolver" # External DNS
    },
    {
      service = "bedrock-runtime" # Bedrock LLMs
    }
  ]

  validation {
    condition = length(distinct([
      for endpoint in var.network_endpoints : try(coalesce(endpoint.key, endpoint.service, endpoint.service_name), null)
    ])) == length(var.network_endpoints)
    error_message = "Each network_endpoints entry must have a unique key (`key`, falling back to `service` / `service_name`). Set `key` on entries that share the same service."
  }
}

variable "network_enable_vpc_flow_logs" {
  description = "Enable VPC Flow Logs for the created VPC"
  type        = bool
  default     = false
}

variable "network_vpc_flow_log_retention" {
  description = "Number of days to retain log events. Set to `0` to keep logs indefinitely"
  type        = number
  default     = 7
}

variable "network_firewall" {
  description = "Create an AWS Network Firewall"
  type        = bool
  default     = false
}

variable "network_firewall_delete_protection" {
  description = "Enable delete protection for the AWS Network Firewall"
  type        = bool
  default     = false
}

variable "network_firewall_subnet_change_protection" {
  description = "Enable subnet change protection for the AWS Network Firewall"
  type        = bool
  default     = false
}

variable "network_firewall_create_logging_configuration" {
  description = "Create logging configuration for the AWS Network Firewall"
  type        = bool
  default     = false
}

variable "network_firewall_alert_log_retention" {
  description = "Number of days to retain NFW alert logs. Set to `0` to keep logs indefinitely"
  type        = number
  default     = 7
}

variable "network_firewall_flow_log_retention" {
  description = "Number of days to retain NFW flow logs. Set to `0` to keep logs indefinitely"
  type        = number
  default     = 7
}

variable "network_firewall_policy_stateless_default_actions" {
  description = "Set of actions to take on a packet if it does not match any of the stateless rules in the policy."
  type        = list(string)
  default     = ["aws:pass"]
}

variable "network_firewall_policy_stateless_fragment_default_actions" {
  description = "Set of actions to take on a fragmented packet if it does not match any of the stateless rules in the policy. You must specify one of the standard actions including: `aws:drop`, `aws:pass`, or `aws:forward_to_sfe`"
  type        = list(string)
  default     = ["aws:drop"]
}

variable "network_firewall_policy_stateless_rule_group_reference" {
  description = "Set of configuration blocks containing references to the stateless rule groups that are used in the policy. See [Stateless Rule Group Reference](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/networkfirewall_firewall_policy#stateless-rule-group-reference) for details"
  type = map(object({
    priority     = number
    resource_arn = string
  }))
  default = null
}

variable "network_firewall_policy_stateful_rule_group_reference" {
  description = "Set of configuration blocks containing references to the stateful rule groups that are used in the policy. See [Stateful Rule Group Reference](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/networkfirewall_firewall_policy#stateful-rule-group-reference) for details"
  type = map(object({
    deep_threat_inspection = optional(bool)
    override = optional(object({
      action = optional(string)
    }))
    priority     = optional(number)
    resource_arn = string
  }))
  default = null
}


################################################################################
# DNS
################################################################################

variable "existing_public_route53_zone_id" {
  description = "ID of existing public Route53 hosted zone to use for public DNS records created by external-dns and ACM certificate validation. This is required when create_dns_zones is false and ingress_nginx and internet_facing_ingress_lb are true or when create_acm_certificate is true."
  type        = string
  default     = null
}

variable "existing_private_route53_zone_id" {
  description = "ID of existing private Route53 hosted zone to use for private DNS records created by external-dns. This is required when create_dns_zones is false and ingress_nginx is true with internet_facing_ingress_lb false."
  type        = string
  default     = null
}

variable "create_dns_zones" {
  description = "Create DNS zones for domain_name. Ignored if existing_public_route53_zone_id and existing_private_route53_zone_id are specified."
  type        = bool
  default     = true
}

variable "dns_zones_force_destroy" {
  description = "Force destroy the public and private Route53 zones. Ignored if an existing route53_zone_id is specified or create_dns_zones is false."
  type        = bool
  default     = false
}


################################################################################
# ACM
################################################################################

variable "existing_acm_certificate_arn" {
  description = "ARN of existing ACM certificate to use with the ingress load balancer created by the ingress_nginx module. When specified, create_acm_certificate will be ignored."
  type        = string
  default     = null
}

variable "create_acm_certificate" {
  description = "Create a new ACM certificate for the ingress load balancer to use. Ignored if existing_acm_certificate_arn is specified."
  type        = bool
  default     = false
}


################################################################################
# Storage
################################################################################

variable "existing_s3_bucket_id" {
  description = "ID of existing S3 storage bucket to use for DataRobot application file storage. When specified, all other storage variables will be ignored with the exception of s3_bucket_kms_key_arn."
  type        = string
  default     = null
}

variable "s3_bucket_kms_key_arn" {
  description = "ARN of a KMS key used to encrypt the S3 storage bucket. The DataRobot application is granted permission to use this key. When create_storage is true, the created bucket is configured to use this key for default server-side encryption (SSE-KMS) instead of SSE-S3 (AES256). Unlike the other storage variables, this is also applied when an existing_s3_bucket_id is specified, so that the application can read and write objects in an externally managed bucket encrypted with a customer managed key."
  type        = string
  default     = null
}

variable "create_storage" {
  description = "Create a new S3 storage bucket to use for DataRobot application file storage. Ignored if an existing_s3_bucket_id is specified."
  type        = bool
  default     = true
}

variable "storage_force_destroy" {
  description = "Force destroy the S3 storage bucket. Ignored if create_storage is false."
  type        = bool
  default     = false
}

variable "storage_versioning" {
  description = "Map containing versioning configuration."
  type        = map(string)
  default     = {}
}

variable "storage_lifecycle_rule" {
  description = "List of maps containing configuration of object lifecycle management."
  type        = any
  default     = []
}

variable "storage_replication_configuration" {
  description = "Map containing cross-region replication configuration."
  type        = any
  default     = {}
}

variable "storage_object_lock_enabled" {
  description = "Whether S3 bucket should have an Object Lock configuration enabled."
  type        = bool
  default     = false
}

variable "storage_object_lock_configuration" {
  description = "Map containing S3 object locking configuration."
  type        = any
  default     = {}
}


################################################################################
# Container Registry
################################################################################

variable "create_container_registry" {
  description = "Create DataRobot image builder container repositories in Amazon Elastic Container Registry"
  type        = bool
  default     = true
}

variable "container_registry_repo_prefix" {
  description = "Prefix to apply to created repositories. If not specified, the `name` variable will be used as the prefix. Ignored if create_container_registry is false."
  type        = string
  default     = null
}

variable "container_registry_repos" {
  description = "Repositories to create. Ignored if create_container_registry is false."
  type        = set(string)
  default = [
    "base-image",
    "custom-apps-managed-image",
    "custom-jobs/managed-image",
    "ephemeral-image",
    "managed-image",
    "pipelines-api/managed-images",
    "services/custom-model-conversion",
    "spark-batch-image",
    "workload-api/managed-workloads"
  ]
}

variable "container_registry_repos_scan_on_push" {
  description = "Indicates whether images are scanned after being pushed to the repository (`true`) or not scanned (`false`). Ignored if create_container_registry is false."
  type        = bool
  default     = false
}

variable "container_registry_repos_force_destroy" {
  description = "Force destroy the ECR repositories. Ignored if create_container_registry is false."
  type        = bool
  default     = false
}

variable "container_registry_create_repository_policy" {
  description = "Indicates whether to create a repository policy for the ECR repositories. Ignored if create_container_registry is false. The spark-batch-image repository is always given a policy regardless of this setting, because EMR Serverless can only be granted access to pull the SAFER Spark image through a repository policy."
  type        = bool
  default     = true
}


################################################################################
# Pull-Through Cache
################################################################################

variable "create_pull_through_cache" {
  description = "Create an ECR pull through cache rule for Docker Hub. Requires pull_through_cache_dockerhub_username and pull_through_cache_dockerhub_access_token."
  type        = bool
  default     = false
}

variable "pull_through_cache_dockerhub_username" {
  description = "Docker Hub username the pull through cache uses to authenticate to Docker Hub. Required when create_pull_through_cache is true."
  type        = string
  default     = null
}

variable "pull_through_cache_dockerhub_access_token" {
  description = "Docker Hub personal access token the pull through cache uses to authenticate to Docker Hub. Required when create_pull_through_cache is true. Stored in AWS Secrets Manager and in Terraform state."
  type        = string
  default     = null
  sensitive   = true
}

variable "pull_through_cache_repository_prefix" {
  description = "ECR repository prefix for the pull through cache rule. Cached images are pulled as <account>.dkr.ecr.<region>.amazonaws.com/<prefix>/<namespace>/<image>:<tag>. Must be unique within the account and region."
  type        = string
  default     = "dockerhub-remote"
}

variable "pull_through_cache_secret_name" {
  description = "Name of the Secrets Manager secret holding the Docker Hub credentials. ECR requires the name to start with `ecr-pullthroughcache/`."
  type        = string
  default     = "ecr-pullthroughcache/dockerhub"

  validation {
    condition     = startswith(var.pull_through_cache_secret_name, "ecr-pullthroughcache/")
    error_message = "pull_through_cache_secret_name must start with \"ecr-pullthroughcache/\"."
  }
}

variable "pull_through_cache_secret_recovery_window_in_days" {
  description = "Number of days Secrets Manager waits before deleting the Docker Hub credentials secret. Set to 0 to delete immediately so the secret name can be reused right away."
  type        = number
  default     = 30
}

variable "pull_through_cache_expiration_days" {
  description = "When set, creates an ECR repository creation template that expires cached images this many days after they are cached. Expired images are pulled from Docker Hub again on the next request. Only applies to repositories the pull through cache creates after the template exists."
  type        = number
  default     = null
}


################################################################################
# Kubernetes
################################################################################

variable "existing_eks_cluster_name" {
  description = "Name of existing EKS cluster to use. When specified, all other kubernetes variables will be ignored."
  type        = string
  default     = null
}

variable "create_kubernetes_cluster" {
  description = "Create a new Amazon Elastic Kubernetes Cluster. All kubernetes and helm chart variables are ignored if this variable is false."
  type        = bool
  default     = true
}

variable "existing_kubernetes_node_subnets" {
  description = "List of existing subnet IDs to be used for the EKS cluster. Required when an existing_network_id is specified. Ignored if create_network is true and no existing_network_id is specified. Subnets must adhere to VPC requirements and considerations https://docs.aws.amazon.com/eks/latest/userguide/network_reqs.html."
  type        = list(string)
  default     = null
}

variable "kubernetes_cluster_version" {
  description = "EKS cluster version"
  type        = string
  default     = "1.33"
}

variable "kubernetes_authentication_mode" {
  description = "The authentication mode for the cluster. Valid values are `CONFIG_MAP`, `API` or `API_AND_CONFIG_MAP`"
  type        = string
  default     = "API_AND_CONFIG_MAP"
}

variable "kubernetes_enable_irsa" {
  description = "Determines whether to create an OpenID Connect Provider for EKS to enable IRSA"
  type        = bool
  default     = true
}

variable "kubernetes_cluster_encryption_config" {
  description = "Configuration block with encryption configuration for the cluster. To disable secret encryption, set this value to `{}`"
  type        = any
  default = {
    resources = ["secrets"]
  }
}

variable "kubernetes_enable_auto_mode_custom_tags" {
  description = "Determines whether to enable permissions for custom tags resources created by EKS Auto Mode"
  type        = bool
  default     = true
}

variable "kubernetes_iam_role_arn" {
  description = "Existing IAM role ARN for the cluster. If not specified, a new one will be created."
  type        = string
  default     = null
}

variable "kubernetes_iam_role_name" {
  description = "Name to use on IAM role created"
  type        = string
  default     = null
}

variable "kubernetes_iam_role_use_name_prefix" {
  description = "Determines whether the IAM role name (`kubernetes_iam_role_name`) is used as a prefix"
  type        = bool
  default     = false
}

variable "kubernetes_iam_role_permissions_boundary" {
  description = "ARN of the policy that is used to set the permissions boundary for the IAM role"
  type        = string
  default     = null
}

variable "kubernetes_enable_cluster_creator_admin_permissions" {
  description = "Indicates whether or not to add the cluster creator (the identity used by Terraform) as an administrator via access entry"
  type        = bool
  default     = true
}

variable "kubernetes_cluster_access_entries" {
  description = "Map of access entries to add to the cluster"
  type        = any
  default     = {}
}

variable "kubernetes_cluster_endpoint_public_access" {
  description = "Indicates whether or not the Amazon EKS public API server endpoint is enabled"
  type        = bool
  default     = true
}

variable "kubernetes_cluster_endpoint_public_access_cidrs" {
  description = "List of CIDR blocks which can access the Amazon EKS public API server endpoint"
  type        = list(string)
  default = [
    "0.0.0.0/0"
  ]
}

variable "kubernetes_cluster_endpoint_private_access_cidrs" {
  description = "List of additional CIDR blocks allowed to access the Amazon EKS private API server endpoint. By default only the kubernetes nodes are allowed, if any other hosts such as a provisioner need to access the EKS private API endpoint they need to be added here."
  type        = list(string)
  default     = []
}

variable "kubernetes_cluster_addons" {
  description = "Map of cluster addon configurations to enable for the cluster. Addon name can be the map keys or set with `name`"
  type        = any
  default = {
    coredns = {}
    eks-pod-identity-agent = {
      before_compute       = true
      configuration_values = "{\"agent\": {\"additionalArgs\": {\"-b\": \"169.254.170.23\"}}}" # disable ipv6
    }
    kube-proxy = {}
    vpc-cni = {
      before_compute              = true
      resolve_conflicts_on_create = "OVERWRITE"
      # configuration_values        = "{\"enableNetworkPolicy\": \"true\", \"env\": {\"ENABLE_PREFIX_DELEGATION\": \"true\", \"WARM_PREFIX_TARGET\": \"1\"}}"
      configuration_values = "{\"env\": {\"ENABLE_PREFIX_DELEGATION\": \"true\", \"WARM_PREFIX_TARGET\": \"1\"}}"
    }
  }
}

variable "kubernetes_node_security_group_additional_rules" {
  description = "List of additional security group rules to add to the node security group created. Set `source_cluster_security_group = true` inside rules to set the `cluster_security_group` as source"
  type        = any
  default     = {}
}

variable "kubernetes_node_security_group_enable_recommended_rules" {
  description = "Determines whether to enable recommended security group rules for the node security group created. This includes node-to-node TCP ingress on ephemeral ports and allows all egress traffic"
  type        = bool
  default     = true
}

variable "kubernetes_node_groups" {
  description = "Map of EKS managed node groups. See https://github.com/terraform-aws-modules/terraform-aws-eks/tree/master/modules/eks-managed-node-group for further configuration options."
  type        = any
  default = {
    r-4x = {
      create                   = true
      use_name_prefix          = false
      iam_role_use_name_prefix = false
      ami_type                 = "AL2023_x86_64_STANDARD"
      instance_types           = ["r6a.4xlarge", "r6i.4xlarge", "r5.4xlarge", "r4.4xlarge"]
      desired_size             = 1
      min_size                 = 0
      max_size                 = 10
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_type = "gp3"
            volume_size = 200
            encrypted   = true
          }
        }
      }
      labels = {
        "datarobot.com/node-capability" = "cpu"
      }
      taints = {}
    }
    g4dn-2x = {
      create                   = true
      use_name_prefix          = false
      ami_type                 = "AL2023_x86_64_NVIDIA"
      instance_types           = ["g4dn.2xlarge"]
      desired_size             = 0
      min_size                 = 0
      max_size                 = 10
      iam_role_use_name_prefix = false
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_type = "gp3"
            volume_size = 200
            encrypted   = true
          }
        }
      }
      labels = {
        "datarobot.com/node-capability" = "gpu"
        "datarobot.com/gpu-type"        = "nvidia-t4-2x"
      }
      taints = {
        nvidia_gpu = {
          key    = "nvidia.com/gpu"
          value  = "true"
          effect = "NO_SCHEDULE"
        }
      }
    }
  }
}

variable "kubernetes_node_groups_scale_from_zero" {
  description = "Allow cluster-autoscaler to scale node groups to/from zero. This creates copies of each node group in each availability zone and adds node-template tags to the node group autoscaling groups. More info: https://github.com/kubernetes/autoscaler/blob/master/cluster-autoscaler/cloudprovider/aws/README.md#Auto-discovery-setup"
  type        = bool
  default     = true
}


################################################################################
# App Identity
################################################################################

variable "existing_app_role_arn" {
  description = "ARN of existing IAM role which represents the DataRobot application"
  type        = string
  default     = null
}

variable "create_app_identity" {
  description = "Create an IAM role for the DataRobot application service accounts"
  type        = bool
  default     = true
}

variable "app_identity_name" {
  description = "Name of the IAM role for the DataRobot application. Defaults to <name>-app-irsa."
  type        = string
  default     = null
}

variable "app_identity_additional_s3_buckets" {
  description = "Names of additional S3 buckets the DataRobot application role is granted the same access as the storage bucket, e.g. customer buckets for S3 ingestion. Cross-account buckets must also allow the role in their bucket policy."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "app_identity_additional_kms_key_arns" {
  description = "ARNs of KMS keys protecting the app_identity_additional_s3_buckets, if they use SSE-KMS with customer managed keys. The DataRobot application role is granted the same key permissions as for s3_bucket_kms_key_arn. Cross-account keys must also allow the role in their key policy."
  type        = list(string)
  default     = []
  nullable    = false
}

variable "datarobot_namespace" {
  description = "Kubernetes namespace in which the DataRobot application will be installed"
  type        = string
  default     = "dr-app"
}


################################################################################
# PostgreSQL
################################################################################

variable "create_postgres" {
  description = "Whether to create a RDS postgres instance"
  type        = bool
  default     = false
}

variable "existing_postgres_subnets" {
  description = "List of existing subnet IDs to be used for the RDS postgres instance. Required when an existing_network_id is specified."
  type        = list(string)
  default     = null
}

variable "postgres_name" {
  description = "Name of the RDS postgres instance. If not specified, the `name` variable will be used."
  type        = string
  default     = null
}

variable "postgres_subnet_group_name" {
  description = "Name of RDS postgres instance DB subnet group."
  type        = string
  default     = null
}

variable "postgres_subnet_group_use_name_prefix" {
  description = "Determines whether to use subnet_group_name as is or create a unique name beginning with the subnet_group_name as the prefix"
  type        = bool
  default     = true
}

variable "postgres_additional_ingress_cidr_blocks" {
  description = "Additional CIDR blocks allowed to reach the PostgreSQL port"
  type        = list(string)
  default     = []
}

variable "postgres_egress_with_cidr_blocks" {
  description = "List of egress rules to create for the PostgreSQL security group where 'cidr_blocks' is used. See https://github.com/terraform-aws-modules/terraform-aws-security-group/blob/master/README.md#input_egress_with_cidr_blocks for more details."
  type        = list(map(string))
  default     = []
}

variable "postgres_engine_version" {
  description = "The engine version to use"
  type        = string
  default     = "17"
}

variable "postgres_family" {
  description = "Postgres family variable to support major version upgrades"
  type        = string
  default     = "postgres17"
}

variable "postgres_instance_class" {
  description = "The instance type of the RDS instance"
  type        = string
  default     = "db.m6g.large"
}

variable "postgres_allocated_storage" {
  description = "The allocated storage in gigabytes"
  type        = number
  default     = 20
}

variable "postgres_max_allocated_storage" {
  description = "Specifies the value for Storage Autoscaling"
  type        = number
  default     = 500
}

variable "postgres_backup_retention_period" {
  description = "The days to retain backups for"
  type        = number
  default     = 7
}

variable "postgres_skip_final_snapshot" {
  description = "Whether to skip the final snapshot before the DB instance is deleted"
  type        = bool
  default     = true
}

variable "postgres_final_snapshot_identifier_prefix" {
  description = "Prefix for the final snapshot identifier when postgres_skip_final_snapshot is false"
  type        = string
  default     = "final"
}

variable "postgres_deletion_protection" {
  description = "The database can't be deleted when this value is set to true"
  type        = bool
  default     = false
}

variable "postgres_parameters" {
  description = "Parameters to add to the Postgres parameter group"
  type = list(object({
    name         = string
    value        = string
    apply_method = optional(string)
  }))
  default = [
    {
      name  = "password_encryption"
      value = "scram-sha-256"
    }
  ]
}

variable "postgres_apply_immediately" {
  description = "Specifies whether any database modifications are applied immediately, or during the next maintenance window"
  type        = bool
  default     = false
}

variable "postgres_create_route53_cname_record" {
  description = "Create `postgres` CNAME in private zone"
  type        = bool
  default     = true
}

variable "postgres_allow_major_version_upgrade" {
  description = "Indicates that major version upgrades are allowed. Changing this parameter does not result in an outage and the change is asynchronously applied as soon as possible"
  type        = bool
  default     = true
}

################################################################################
# Redis
################################################################################

variable "create_redis" {
  description = "Whether to create a Elasticache Redis instance"
  type        = bool
  default     = false
}

variable "existing_redis_subnets" {
  description = "List of existing subnet IDs to be used for the Elasticache Redis instance. Required when an existing_network_id is specified."
  type        = list(string)
  default     = null
}

variable "redis_name" {
  description = "Name of the Elasticache Redis instance. If not specified, the `name` variable will be used."
  type        = string
  default     = null
}

variable "redis_subnet_group_name" {
  description = "The name of the Elasticache Redis subnet group."
  type        = string
  default     = null
}

variable "redis_engine_version" {
  description = "The Elasticache engine version to use"
  type        = string
  default     = "7.0"
}

variable "redis_node_type" {
  description = "The instance type of the RDS instance"
  type        = string
  default     = "cache.t4g.medium"
}

variable "redis_replicas_per_node_group" {
  description = "Number of Elasticache Redis replica nodes in addition to the primary. Keep at least 1 when Multi-AZ is enabled."
  type        = number
  default     = 2

  validation {
    condition     = var.redis_replicas_per_node_group >= 0 && var.redis_replicas_per_node_group <= 5
    error_message = "redis_replicas_per_node_group must be between 0 and 5."
  }
}

variable "redis_snapshot_retention" {
  description = "Number of days for which ElastiCache will retain automatic cache cluster snapshots before deleting them"
  type        = number
  default     = 7
}


################################################################################
# MongoDB
################################################################################

variable "create_mongodb" {
  description = "Whether to create a MongoDB Atlas instance"
  type        = bool
  default     = false
}

variable "existing_mongodb_subnets" {
  description = "List of existing subnet IDs to be used for the MongoDB Atlas instance. Required when an existing_network_id is specified."
  type        = list(string)
  default     = null
}

variable "mongodb_name" {
  description = "Name of the MongoDB Atlas instance. If not specified, the `name` variable will be used."
  type        = string
  default     = null
}

variable "mongodb_version" {
  description = "MongoDB version"
  type        = string
  default     = "7.0"
}

variable "mongodb_atlas_org_id" {
  description = "Atlas organization ID"
  type        = string
  default     = null
}

variable "mongodb_atlas_public_key" {
  description = "Public API key for Mongo Atlas"
  type        = string
  default     = "atlas-public-key"
}

variable "mongodb_atlas_private_key" {
  description = "Private API key for Mongo Atlas"
  type        = string
  default     = "atlas-private-key"
}

variable "mongodb_termination_protection_enabled" {
  description = "Enable protection to avoid accidental production cluster termination"
  type        = bool
  default     = false
}

variable "mongodb_audit_enable" {
  type        = bool
  description = "Enable database auditing for production instances only(cost incurred 10%)"
  default     = false
}

variable "mongodb_atlas_auto_scaling_disk_gb_enabled" {
  description = "Enable Atlas disk size autoscaling"
  type        = bool
  default     = true
}

variable "mongodb_atlas_disk_size" {
  description = "Starting atlas disk size"
  type        = string
  default     = "20"
}

variable "mongodb_atlas_instance_type" {
  description = "atlas instance type"
  type        = string
  default     = "M30"
}

variable "mongodb_enable_mongoatlas_autoscaling" {
  description = "Enable compute autoscaling on the MongoDB Atlas cluster"
  type        = bool
  default     = true
}

variable "mongodb_atlas_autoscaling_min_instance_size" {
  description = "Minimum instance size when compute autoscaling is enabled"
  type        = string
  default     = "M10"
}

variable "mongodb_atlas_autoscaling_max_instance_size" {
  description = "Maximum instance size when compute autoscaling is enabled"
  type        = string
  default     = "M80"
}

variable "mongodb_admin_username" {
  description = "MongoDB admin username"
  type        = string
  default     = "pcs-mongodb"
}

variable "mongodb_admin_arns" {
  description = "List of AWS IAM Principal ARNs to provide admin access to"
  type        = set(string)
  default     = []
}

variable "mongodb_enable_slack_alerts" {
  description = "Enable alert notifications to a Slack channel. When `true`, `slack_api_token` and `slack_notification_channel` must be set."
  type        = string
  default     = false
}

variable "mongodb_slack_api_token" {
  description = "Slack API token to use for alert notifications. Required when `enable_slack_alerts` is `true`."
  type        = string
  default     = null
}

variable "mongodb_slack_notification_channel" {
  description = "Slack channel to send alert notifications to. Required when `enable_slack_alerts` is `true`."
  type        = string
  default     = null
}

variable "mongodb_backup_schedule" {
  description = "Configuration for the MongoDB Atlas cloud backup schedule policy items and cross-region copy settings"
  type = object({
    policy_item_hourly = optional(object({
      frequency_interval = optional(number, 6)
      retention_unit     = optional(string, "days")
      retention_value    = optional(number, 7)
    }), {})
    policy_item_daily = optional(object({
      frequency_interval = optional(number, 1)
      retention_unit     = optional(string, "days")
      retention_value    = optional(number, 30)
    }), {})
    policy_item_weekly = optional(object({
      frequency_interval = optional(number, 6)
      retention_unit     = optional(string, "days")
      retention_value    = optional(number, 30)
    }), {})
    policy_item_monthly = optional(object({
      frequency_interval = optional(number, 1)
      retention_unit     = optional(string, "months")
      retention_value    = optional(number, 1)
    }), {})
    copy_settings = optional(object({
      enabled            = optional(bool, true)
      cloud_provider     = optional(string, "AWS")
      frequencies        = optional(list(string), ["DAILY"])
      should_copy_oplogs = optional(bool, false)
    }), {})
  })
  default = {}
}


################################################################################
# RabbitMQ
################################################################################

variable "create_rabbitmq" {
  description = "Whether to create an AMQ RabbitMQ instance"
  type        = bool
  default     = false
}

variable "existing_rabbitmq_subnets" {
  description = "List of existing subnet IDs to be used for the AMQ RabbitMQ instance. Required when an existing_network_id is specified."
  type        = list(string)
  default     = null
}

variable "rabbitmq_engine_version" {
  description = "Version of the broker engine. See the [AmazonMQ Broker Engine docs](https://docs.aws.amazon.com/amazon-mq/latest/developer-guide/broker-engine.html) for supported versions."
  type        = string
  default     = "3.13"
}

variable "rabbitmq_auto_minor_version_upgrade" {
  type        = bool
  description = "Whether to automatically upgrade to new minor versions of brokers as Amazon MQ makes releases available."
  default     = true
}

variable "rabbitmq_instance_type" {
  description = "Broker's instance type. For example, `mq.t3.micro`, `mq.m5.large`."
  type        = string
  default     = "mq.m5.large"
}

variable "rabbitmq_authentication_strategy" {
  description = "Authentication strategy used to secure the broker"
  type        = string
  default     = "simple"
}

variable "rabbitmq_username" {
  description = "RabbitMQ broker usernmae"
  type        = string
  default     = "pcs-rabbitmq"
}

variable "rabbitmq_enable_cloudwatch_logs" {
  type        = bool
  description = "Export RabbitMQ logs to CloudWatch"
  default     = false
}

variable "rabbitmq_cloudwatch_log_group_retention_in_days" {
  type        = string
  description = "CloudWatch log retention for RabbitMQ"
  default     = 90
}


################################################################################
# Helm Charts
################################################################################

variable "install_helm_charts" {
  description = "Whether to install helm charts into the target EKS cluster. All other helm chart variables are ignored if this is `false`."
  type        = bool
  default     = true
}

variable "aws_load_balancer_controller" {
  description = "Install the aws-load-balancer-controller helm chart to use AWS Network Load Balancers as ingress to the EKS cluster. All other aws_load_balancer_controller variables are ignored if this variable is false."
  type        = bool
  default     = true
}

variable "aws_load_balancer_controller_version" {
  description = "Version of the aws-load-balancer-controller helm chart to install"
  type        = string
  default     = "3.6.1"
}

variable "aws_load_balancer_controller_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "aws_ebs_csi_driver" {
  description = "Install the aws-ebs-csi-driver helm chart to enable use of EBS for Kubernetes persistent volumes. All other ebs_csi_driver variables are ignored if this variable is false"
  type        = bool
  default     = true
}

variable "aws_ebs_csi_driver_version" {
  description = "Version of the aws-ebs-csi-driver helm chart to install"
  type        = string
  default     = "2.67.1"
}

variable "aws_ebs_csi_driver_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "cluster_autoscaler" {
  description = "Install the cluster-autoscaler helm chart to enable horizontal autoscaling of the EKS cluster nodes. All other cluster_autoscaler variables are ignored if this variable is false"
  type        = bool
  default     = true
}

variable "cluster_autoscaler_version" {
  description = "Version of the cluster-autoscaler helm chart to install. The chart minor maps to a cluster-autoscaler app minor, which must match kubernetes_cluster_version, so keep this patch-scoped and bump it together with the EKS version."
  type        = string
  default     = "9.51.0"
}

variable "cluster_autoscaler_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "descheduler" {
  description = "Install the descheduler helm chart to enable rescheduling of pods. All other descheduler variables are ignored if this variable is false"
  type        = bool
  default     = true
}

variable "descheduler_version" {
  description = "Version of the descheduler helm chart to install"
  type        = string
  default     = "0.37.0"
}

variable "descheduler_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "ingress_nginx" {
  description = "Install the ingress-nginx helm chart to use as the ingress controller for the EKS cluster. All other ingress_nginx variables are ignored if this variable is false."
  type        = bool
  default     = true
}

variable "ingress_nginx_version" {
  description = "Version of the ingress-nginx helm chart to install"
  type        = string
  default     = "4.15.1"
}

variable "ingress_nginx_use_acm_cert" {
  description = "Use ACM certificate on the ingress NLB to terminate TLS. Only applicable when `create_acm_certificate` or `existing_acm_certificate_arn` is set."
  type        = bool
  default     = true
}

variable "internet_facing_ingress_lb" {
  description = "Determines the type of NLB created for EKS ingress. If true, an internet-facing NLB will be created. If false, an internal NLB will be created. Ignored when ingress_nginx is false."
  type        = bool
  default     = true
}

variable "ingress_nginx_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "cert_manager" {
  description = "Install the cert-manager helm chart. All other cert_manager variables are ignored if this variable is false."
  type        = bool
  default     = true
}

variable "cert_manager_version" {
  description = "Version of the cert-manager helm chart to install"
  type        = string
  default     = "v1.21.2"
}

variable "cert_manager_letsencrypt_clusterissuers" {
  description = "Whether to create letsencrypt-prod and letsencrypt-staging ClusterIssuers"
  type        = bool
  default     = true
}

variable "cert_manager_letsencrypt_email_address" {
  description = "Email address for the certificate owner. Let's Encrypt will use this to contact you about expiring certificates, and issues related to your account. Only required if cert_manager_letsencrypt_clusterissuers is true."
  type        = string
  default     = "user@example.com"
}

variable "cert_manager_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "external_dns" {
  description = "Install the external_dns helm chart to create DNS records for ingress resources matching the domain_name variable. All other external_dns variables are ignored if this variable is false."
  type        = bool
  default     = true
}

variable "external_dns_version" {
  description = "Version of the external-dns helm chart to install"
  type        = string
  default     = "1.23.0"
}

variable "external_dns_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "external_secrets" {
  description = "Install the external_secrets helm chart to manage external secrets resources in the EKS cluster. All other external_secrets variables are ignored if this variable is false."
  type        = bool
  default     = false
}

variable "external_secrets_version" {
  description = "Version of the external-secrets helm chart to install"
  type        = string
  default     = "2.13.0"
}

variable "external_secrets_secrets_manager_arns" {
  description = "List of Secrets Manager ARNs that contain secrets to mount using External Secrets"
  type        = list(string)
  default     = []
}

variable "external_secrets_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "nvidia_gpu_operator" {
  description = "Install the nvidia-gpu-operator helm chart to manage NVIDIA GPU resources in the EKS cluster. All other nvidia_gpu_operator variables are ignored if this variable is false."
  type        = bool
  default     = false
}

variable "nvidia_gpu_operator_version" {
  description = "Version of the nvidia-gpu-operator helm chart to install"
  type        = string
  default     = "v26.7.2"
}

variable "nvidia_gpu_operator_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "metrics_server" {
  description = "Install the metrics-server helm chart to expose resource metrics for Kubernetes built-in autoscaling pipelines. All other metrics_server variables are ignored if this variable is false."
  type        = bool
  default     = true
}

variable "metrics_server_version" {
  description = "Version of the metrics-server helm chart to install"
  type        = string
  default     = "3.14.0"
}

variable "metrics_server_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "cilium" {
  description = "Install the cilium helm chart to provide extended cluster networking and security features. All other cilium variables are ignored if this variable is false."
  type        = bool
  default     = false
}

variable "cilium_version" {
  description = "Version of the cilium helm chart to install"
  type        = string
  default     = "1.18.3"
}

variable "cilium_values_overrides" {
  description = "Values in raw yaml format to pass to helm."
  type        = string
  default     = null
}

variable "kyverno" {
  description = "Install the kyverno helm chart to manage policies within the Kubernetes cluster"
  type        = bool
  default     = false
}

variable "kyverno_version" {
  description = "Version of the kyverno helm chart to install"
  type        = string
  default     = "3.9.2"
}

variable "kyverno_values_overrides" {
  description = "Values in raw yaml format to pass to the kyverno helm chart."
  type        = string
  default     = null
}

variable "kyverno_policies" {
  description = "Install the Pod Security Standard policies"
  type        = bool
  default     = true
}

variable "kyverno_policies_version" {
  description = "Version of the kyverno-policies helm chart to install"
  type        = string
  default     = "3.9.2"
}

variable "kyverno_policies_values_overrides" {
  description = "Values in raw yaml format to pass to the kyverno-policies helm chart."
  type        = string
  default     = null
}

variable "kyverno_notation_aws" {
  description = "Install kyverno-notation-aws helm chart which executes the AWS Signer plugin for Notation to verify image signatures and attestations."
  type        = bool
  default     = false
}

variable "kyverno_notation_aws_version" {
  description = "Version of the kyverno-notation-aws helm chart to install"
  type        = string
  default     = "1.1.0"
}

variable "kyverno_notation_aws_values_overrides" {
  description = "Values in raw yaml format to pass to the kyverno-notation-aws helm chart."
  type        = string
  default     = null
}

variable "kyverno_notation_aws_signer_profile_arn" {
  description = "ARN of the signer profile to use for image signature verification with kyverno-notation-aws. Required if kyverno_notation_aws is true."
  type        = string
  default     = null
}

variable "kyverno_policy_validation_failure_action" {
  description = "Kyverno policy validation failure action. Determines whether Kyverno will enforce policies or just report violations when a policy validation failure occurs."
  type        = string
  default     = "Enforce"

  validation {
    condition     = contains(["Enforce", "Audit"], var.kyverno_policy_validation_failure_action)
    error_message = "Invalid value for kyverno_policy_validation_failure_action. Allowed values are 'Enforce' or 'Audit'."
  }
}

variable "kyverno_policy_failure_policy" {
  description = "Kyverno policy failure policy. Determines what action to take when a webhook fails to respond."
  type        = string
  default     = "Fail"

  validation {
    condition     = contains(["Fail", "Ignore"], var.kyverno_policy_failure_policy)
    error_message = "Invalid value for kyverno_policy_failure_policy. Allowed values are 'Fail' or 'Ignore'."
  }
}


################################################################################
# Privaete Link Service
################################################################################
variable "existing_ingress_lb_arn" {
  description = "ARN of an existing ingress load balancer to expose as a VPC Endpoint Service. When specified, the load balancer created by the ingress_nginx module will not be used."
  type        = string
  default     = null
}

variable "create_ingress_vpce_service" {
  description = "Expose the internal NLB created by the ingress-nginx controller as a VPC Endpoint Service. Only applies if internet_facing_ingress_lb is false."
  type        = bool
  default     = false
}

variable "ingress_vpce_service_allowed_principals" {
  description = "The ARNs of one or more principals allowed to discover the endpoint service. Only applies if internet_facing_ingress_lb is false."
  type        = list(string)
  default     = null
}

variable "application_dns_name" {
  description = "Application dns name"
  type        = string
  default     = null
}

################################################################################
# Observability
################################################################################

variable "create_observability" {
  description = "Whether to provision observability resources with Cloudwatch, Prometheus and Grafana"
  type        = bool
  default     = false
}
