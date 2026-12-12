output "url" {
  description = "Address people open to chat."
  value       = "https://${var.host}/"
}

output "dns_records" {
  description = "Records to publish at the DNS host: the certificate validation records and a CNAME from the host to the distribution."
  value = concat(
    [
      for option in aws_acm_certificate.this.domain_validation_options : {
        name    = trimsuffix(option.resource_record_name, ".")
        type    = option.resource_record_type
        content = trimsuffix(option.resource_record_value, ".")
      }
    ],
    [{
      name    = var.host
      type    = "CNAME"
      content = aws_cloudfront_distribution.this.domain_name
    }],
  )
}

output "alarm_topic_arn" {
  description = "ARN of the alarm topic: the site-down alarm, the AMI updater, the backup-failure rule and the converge notify it, and the callers' own alarms may too."
  value       = module.availability.sns_topic_arn
}

output "asg_name" {
  description = "Auto Scaling group name, for instance refreshes and break-glass access."
  value       = aws_autoscaling_group.this.name
}

output "instance_role_arn" {
  description = "ARN of the instance's IAM role."
  value       = aws_iam_role.instance.arn
}
