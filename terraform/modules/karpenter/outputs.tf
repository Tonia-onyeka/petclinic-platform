# Outputs for the karpenter module (PETPLAT-73): the values the Helm release and the EC2NodeClass need.

output "karpenter_version" {
  description = "Karpenter chart version these permissions were written for."
  value       = local.karpenter_version
}

output "karpenter_role_arn" {
  description = "IRSA role ARN, set as the eks.amazonaws.com/role-arn annotation on the controller's service account."
  value       = aws_iam_role.controller.arn
}

output "karpenter_queue_name" {
  description = "Interruption queue name (Helm value settings.interruptionQueue)."
  value       = aws_sqs_queue.interruption.name
}

output "karpenter_instance_profile_name" {
  description = "Instance profile for Karpenter nodes (EC2NodeClass spec.instanceProfile)."
  value       = aws_iam_instance_profile.node.name
}

output "spot_service_linked_role_arn" {
  description = "ARN of the EC2 Spot service-linked role created by this module, or null when it is not managed here."
  value       = try(aws_iam_service_linked_role.spot[0].arn, null)
}

output "namespace" {
  description = "Namespace of the service account the role trusts."
  value       = local.namespace
}

output "service_account_name" {
  description = "Service account the role trusts."
  value       = local.service_account_name
}
