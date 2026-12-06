# WAF Count-mode alerts

AWS WAF → CloudWatch metric `AWS/WAFV2 CountedRequests` (per rule) → CloudWatch alarm (Sum > 100 per 5 min) → SNS topic (KMS encrypted) → email to Acompany@email.com.

You only enter the web ACL name. When the stack is created or updated, a Lambda function in the stack reads the web ACL and creates one alarm for every rule in Count mode.

## How it works

### Monitoring and alerting

Count mode rules don't block anything. WAF lets the request through to the ALB and adds 1 to the rule's `CountedRequests` metric in CloudWatch. Each alarm sums its rule's metric over every period and emails you through SNS when the total is over the threshold.

```mermaid
flowchart LR
    Client([Internet client]) -->|HTTP request| WAF

    subgraph WAF["AWS WAF web ACL"]
        R1["Rule A<br/>(Count mode)"]
        R2["Rule B<br/>(Count mode)"]
    end

    WAF -->|request allowed through| ALB[Application Load Balancer]
    ALB --> App[Targets]

    R1 -.->|"+1 when matched"| M1["CloudWatch metric<br/>CountedRequests<br/>Rule = A"]
    R2 -.->|"+1 when matched"| M2["CloudWatch metric<br/>CountedRequests<br/>Rule = B"]

    M1 --> A1{"Alarm<br/>waf-count-&lt;acl&gt;-A<br/>Sum over 5 min &gt; 100?"}
    M2 --> A2{"Alarm<br/>waf-count-&lt;acl&gt;-B<br/>Sum over 5 min &gt; 100?"}

    A1 -->|"ALARM / OK"| SNS["SNS topic<br/>(KMS encrypted)"]
    A2 -->|"ALARM / OK"| SNS
    SNS -->|email| Email([Acompany@email.com])
```

1. A request matches a Count mode rule. WAF records the match and lets the request continue to the ALB.
2. WAF adds the match to that rule's `CountedRequests` metric (dimensions `WebACL`, `Region`, `Rule`).
3. Every period (default 5 minutes), the rule's alarm adds up the count and compares it with the threshold (default 100).
4. When the total is over the threshold for `EvaluationPeriods` periods in a row, the alarm changes to ALARM and publishes to the SNS topic.
5. SNS emails the subscribed address. The email names the alarm, so you can tell which rule caused it.
6. When the count drops back under the threshold, the alarm changes to OK and you get a second email.

### Setup at deploy time

```mermaid
sequenceDiagram
    actor You
    participant CFN as CloudFormation
    participant Fn as Lambda function<br/>(alarm sync)
    participant WAF as AWS WAF
    participant CW as CloudWatch alarms
    participant SNS as SNS topic

    You->>CFN: deploy.sh / create or update stack (WebACLName)
    CFN->>SNS: create topic and email subscription
    SNS-->>You: subscription confirmation email (click to confirm)
    CFN->>Fn: run with web ACL name and alarm settings
    Fn->>WAF: read web ACL rules
    WAF-->>Fn: rules, actions, metric names
    Fn->>CW: create or update one alarm per Count mode rule
    Fn->>CW: delete this stack's alarms for rules no longer in Count mode
    Fn-->>CFN: MonitoredRules, AlarmCount
    CFN-->>You: stack outputs
```

The function runs only when the stack is created, updated or deleted. Rule changes in WAF after that aren't picked up until the next update (see [Keeping alarms up to date](#keeping-alarms-up-to-date)).

## Use

```bash
# 1. Deploy in the ALB's region
./deploy.sh <web-acl-name> <region>

# 2. Click the confirmation link in the "AWS Notification - Subscription Confirmation" email
```

`deploy.sh` prints the rules it found (`MonitoredRules`) and how many alarms it created (`AlarmCount`). The same values are on the stack's **Outputs** tab in the CloudFormation console.

To deploy from the console instead, upload `template.yaml`, enter `WebACLName`, and tick the box that allows CloudFormation to create IAM resources.

### When you need deploy.sh

`deploy.sh` doesn't create web ACLs. The web ACL must already exist. The script only creates or updates the alert stack for it, and it does the same thing as deploying `template.yaml` from the console.

Each web ACL needs its own stack, deployed once. You only need to deploy again in these cases:

| Situation | Deploy needed? |
|---|---|
| Stacks already exist for all your web ACLs, and no rules changed | No. The alarms keep running on their own. |
| You created a new web ACL and want alerts for it | Yes, once: `./deploy.sh <new-web-acl-name> <region>` creates a separate stack for it. |
| You switched a rule into or out of Count mode in an existing web ACL | Yes. Re-run `./deploy.sh` for that web ACL, or update its stack in the console and change `RescanToken`. Otherwise the alarms don't match the new rules. |
| You want a different threshold, period or email address | Yes. Edit the values in `deploy.sh` and re-run it, or update the stack parameters in the console. |

## Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `WebACLName` | (required) | Name of the regional web ACL attached to the ALB. |
| `NotificationEmail` | `Acompany@email.com` | Address subscribed to the SNS topic. |
| `Threshold` | `100` | The alarm fires when a rule's count in one period is greater than this value. |
| `PeriodSeconds` | `300` | Length of each window the count is summed over. |
| `EvaluationPeriods` | `1` | Number of consecutive windows over the threshold before the alarm fires. |
| `RescanToken` | `1` | Change to any new value to make the stack re-read the web ACL's rules. |

### Which rules get an alarm

A rule gets an alarm when both of these are true:

- It is in Count mode. That means the rule's action is `Count`, or, for a rule group, the group's override action is `Count`.
- It has CloudWatch metrics turned on (`VisibilityConfig.CloudWatchMetricsEnabled: true`). Without metrics there is nothing to alarm on, so the rule is skipped.

Each alarm is named `waf-count-<web-acl>-<metric name>` and reads `CountedRequests` with the dimensions `WebACL`, `Region` and `Rule`. The `Rule` value is the rule's `VisibilityConfig.MetricName`, which can differ from the rule's name. With the defaults, you get an email naming the rule when that rule counts more than 100 requests in 5 minutes. All rules share the same `Threshold`, `PeriodSeconds` and `EvaluationPeriods`.

Not covered:

- Individual rules inside a managed rule group that are overridden to Count (`RuleActionOverrides`) while the group itself is not. WAF reports those with different dimensions.
- A combined total across rules. 60 counted requests on each of two rules sends no email.

If the web ACL has no rules in Count mode, the deploy still succeeds, with `MonitoredRules` set to `none` and `AlarmCount` set to `0`. If no web ACL with that name exists in the region, the deploy fails with `Web ACL <name> not found`.

### Keeping alarms up to date

The rules are read only when the stack is created or updated. After you switch a rule to or from Count mode, update the stack:

- `./deploy.sh <web-acl-name> <region>` always re-reads the rules, because it sets `RescanToken` to the current time.
- In the console, choose **Update stack**, keep the current template, and change `RescanToken` to any new value.

On each update, alarms are created for new Count mode rules and deleted for rules that are no longer in Count mode. Deleting the stack deletes all its alarms. The function only deletes alarms with this stack's name prefix that send to this stack's SNS topic, so alarms you created yourself are left alone.

Lambda logs are in the CloudWatch log group created by the stack, kept for 30 days.

### PeriodSeconds

CloudWatch adds up the counted requests (statistic `Sum`) in fixed windows of this length and compares each window's total with `Threshold`. Allowed values are `60`, `300`, `900` and `3600`.

The threshold is per window, so the period decides what "more than 100" means:

| `PeriodSeconds` | Fires when a rule counts more than 100 requests in |
|---|---|
| `60` | 1 minute (most sensitive, fastest alert) |
| `300` | 5 minutes (default) |
| `900` | 15 minutes |
| `3600` | 1 hour (least noisy, slowest alert) |

If you lengthen the period, raise `Threshold` too if you want to keep the same request rate. For example, 100 per 5 minutes is about the same rate as 1200 per hour.

### EvaluationPeriods

The number of consecutive periods that must each be over `Threshold` before the alarm goes to ALARM and sends an email. The time to alert is at least `PeriodSeconds × EvaluationPeriods`.

- `1` (default) alerts on the first window over the threshold. Use it when a short burst matters.
- `3` with `PeriodSeconds=300` alerts only after 15 minutes of sustained counting over the threshold, which ignores one-off spikes.

Periods with no data count as below the threshold (`TreatMissingData: notBreaching`), because WAF publishes nothing when no requests match. A quiet window therefore resets the run of consecutive breaches.

## Notes

- You get one email when an alarm fires (ALARM) and one when it recovers (OK). Remove `OKActions` from the template to stop recovery emails.
- Cost: about $0.10 per alarm per month plus $1 per month for the KMS key.
