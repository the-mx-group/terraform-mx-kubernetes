data "aws_region" "current" {}

data "http" "aws-load-balancer-controller-policy" {
  url = "https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/v${local.ingress_manifest_version}/docs/install/iam_policy.json"
}

# Helm installs a chart's crds/ directory on first install only and never updates it (and clusters built
# before the chart shipped a CRD never got it). So a one-shot Job server-side-applies the CRDs, at the same
# version as the controller, before the helm release is installed or upgraded. Nothing about the CRDs is
# tracked in Terraform state, so existing CRDs are simply adopted and a fresh cluster works from scratch.
data "http" "aws-load-balancer-controller-crds" {
  for_each = toset(["crds.yaml", "gateway-crds.yaml"])
  url      = "https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/v${local.ingress_manifest_version}/helm/aws-load-balancer-controller/crds/${each.key}"
}

locals {
  alb_crds_hash = substr(sha256(join("", [for k in sort(keys(data.http.aws-load-balancer-controller-crds)) : data.http.aws-load-balancer-controller-crds[k].response_body])), 0, 8)
}

resource "kubernetes_service_account_v1" "alb-crds-installer" {
  metadata {
    name      = "alb-crds-installer"
    namespace = "kube-system"
  }
  depends_on = [module.kubernetes]
}

resource "kubernetes_cluster_role_v1" "alb-crds-installer" {
  metadata {
    name = "alb-crds-installer"
  }
  rule {
    api_groups = ["apiextensions.k8s.io"]
    resources  = ["customresourcedefinitions"]
    verbs      = ["get", "list", "create", "patch", "update"]
  }
}

resource "kubernetes_cluster_role_binding_v1" "alb-crds-installer" {
  metadata {
    name = "alb-crds-installer"
  }
  role_ref {
    api_group = "rbac.authorization.k8s.io"
    kind      = "ClusterRole"
    name      = kubernetes_cluster_role_v1.alb-crds-installer.metadata[0].name
  }
  subject {
    kind      = "ServiceAccount"
    name      = kubernetes_service_account_v1.alb-crds-installer.metadata[0].name
    namespace = "kube-system"
  }
}

resource "kubernetes_config_map_v1" "alb-crds" {
  metadata {
    name      = "alb-crds"
    namespace = "kube-system"
  }
  data       = { for file, doc in data.http.aws-load-balancer-controller-crds : file => doc.response_body }
  depends_on = [module.kubernetes]
}

resource "kubernetes_job_v1" "alb-crds-installer" {
  # Jobs are immutable, so the name carries the controller version and a hash of the CRDs: a new version
  # (or changed CRD content) replaces the job, which re-runs the apply.
  metadata {
    name      = "alb-crds-${replace(local.ingress_manifest_version, ".", "-")}-${local.alb_crds_hash}"
    namespace = "kube-system"
  }
  spec {
    backoff_limit = 3
    template {
      metadata {}
      spec {
        service_account_name = kubernetes_service_account_v1.alb-crds-installer.metadata[0].name
        restart_policy       = "OnFailure"
        node_selector        = { "kubernetes.io/os" = "linux" }
        container {
          name    = "kubectl"
          image   = "registry.k8s.io/kubectl:v${var.kubernetes_version}.0"
          command = ["kubectl", "apply", "--server-side", "--force-conflicts", "--filename", "/crds"]
          volume_mount {
            name       = "crds"
            mount_path = "/crds"
          }
        }
        volume {
          name = "crds"
          config_map {
            name = kubernetes_config_map_v1.alb-crds.metadata[0].name
          }
        }
      }
    }
  }
  wait_for_completion = true
  timeouts {
    create = "5m"
    update = "5m"
  }
  depends_on = [kubernetes_cluster_role_binding_v1.alb-crds-installer]
}

resource "aws_iam_policy" "aws-load-balancer-controller-policy" {
  name   = "${local.cluster_name}-AWSLoadBalancerControllerIAMPolicy"
  policy = data.http.aws-load-balancer-controller-policy.response_body
}

resource "aws_iam_role" "aws-load-balancer-controller-role" {
  name = "${local.cluster_name}-aws-load-balancer-controller-role"
  assume_role_policy = templatefile("${path.module}/policy/oidc_assume_role_policy.json", {
    OIDC_ARN  = module.kubernetes.oidc_provider_arn,
    OIDC_URL  = module.kubernetes.oidc_provider,
    NAMESPACE = "kube-system",
    SA_NAME   = "aws-load-balancer-controller"
  })
  tags = {
    "ServiceAccountName"      = "aws-load-balancer-controller"
    "ServiceAccountNameSpace" = "kube-system"
  }
  depends_on = [module.kubernetes]
}

resource "aws_iam_role_policy_attachment" "aws-load-balancer-controller-role" {
  role       = aws_iam_role.aws-load-balancer-controller-role.name
  policy_arn = aws_iam_policy.aws-load-balancer-controller-policy.arn
  depends_on = [aws_iam_role.aws-load-balancer-controller-role]
}

resource "kubernetes_service_account_v1" "aws-load-balancer-controller" {
  metadata {
    name      = "aws-load-balancer-controller"
    namespace = "kube-system"
    annotations = {
      "eks.amazonaws.com/role-arn" = aws_iam_role.aws-load-balancer-controller-role.arn
    }
  }

  depends_on = [aws_iam_role_policy_attachment.aws-load-balancer-controller-role]
}

resource "helm_release" "aws-load-balancer-controller" {
  name       = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = local.ingress_helm_version
  namespace  = "kube-system"

  set = [
    {
      name  = "clusterName"
      value = local.cluster_name
    },
    {
      name  = "serviceAccount.create"
      value = false
    },
    {
      name  = "region"
      value = data.aws_region.current.region
    },
    {
      name  = "vpcId"
      value = data.aws_vpc.kubernetes.id
    },
    {
      name  = "serviceAccount.name"
      value = "aws-load-balancer-controller"
    },
    {
      name  = "podDisruptionBudget.maxUnavailable"
      value = "1"
    },
    {
      name  = "nodeSelector.kubernetes\\.io/os"
      value = "linux"
    },

  ]

  depends_on = [
    module.kubernetes,
    kubernetes_service_account_v1.aws-load-balancer-controller,
    kubernetes_job_v1.alb-crds-installer,
  ]
}
