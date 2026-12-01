locals {
  cluster_name      = var.prog_name
  friendly_name     = var.name
  metrics_namespace = "metrics"
  create_vpc        = var.vpc_id == null
  create_nat_gateway = length(var.private_subnets.networks) > 0 && var.private_subnets.nat_gateway.gateway_id == null

  // ingress
  ingress_helm_version     = "3.7.0" // https://artifacthub.io/packages/helm/aws/aws-load-balancer-controller
  ingress_manifest_version = "3.7.0" // should reference whatever the helm chart points at, since jan 2026 they should match

  // metrics
  metrics_version = "3.14.0"   // latest helm chart from https://github.com/kubernetes-sigs/metrics-server/releases

  // prometheus
  prometheus_stack_version = "94.4.0" // https://artifacthub.io/packages/helm/prometheus-community/kube-prometheus-stack/

  // vertical pod autoscaler
  vpa_version = "0.17.0" // chart version, https://github.com/kubernetes/autoscaler/tree/master/vertical-pod-autoscaler/charts/vertical-pod-autoscaler (app version 1.8.0)

  // karpenter
  karpenter_version = "1.14.4" // https://github.com/aws/karpenter-provider-aws/releases

  // external-dns
  external_dns_version = "1.24.0" // curl -s https://kubernetes-sigs.github.io/external-dns/index.yaml | grep version | head -n 6

  // efs csi driver
  efs_csi_version = "4.6.0" // https://github.com/kubernetes-sigs/aws-efs-csi-driver/releases (helm chart version)

  // NOTE: the terraform-aws-modules/eks module versions in kubernetes.tf and karpenter/iam.tf can't live here,
  // because Terraform requires module version constraints to be literals.

}
