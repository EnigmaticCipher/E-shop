
import json
import logging
import os
import re
from datetime import datetime, timezone

import boto3
from botocore.exceptions import BotoCoreError, ClientError

LOGGER = logging.getLogger()
LOGGER.setLevel(logging.INFO)

BUCKET = os.environ["BUCKET"]
TABLE = os.environ["TABLE"]
CLUSTER = os.environ.get("CLUSTER", "")
NODEGROUP = os.environ.get("NODEGROUP", "")

S3 = boto3.client("s3")
DYNAMODB = boto3.client("dynamodb")
EKS = boto3.client("eks")


def parse_alarm(event):
    if isinstance(event, dict) and event.get("Records"):
        message = event["Records"][0]["Sns"]["Message"]
        return json.loads(message) if isinstance(message, str) else message
    return event


def scale_up_node_group():
   
    if not CLUSTER or not NODEGROUP:
        return "skipped: CLUSTER/NODEGROUP not configured"

    try:
        group = EKS.describe_nodegroup(
            clusterName=CLUSTER, nodegroupName=NODEGROUP
        )["nodegroup"]
        scaling = group["scalingConfig"]
        desired = int(scaling["desiredSize"])
        maximum = int(scaling["maxSize"])

        if desired >= maximum:
            return f"skipped: already at max size ({maximum})"

        EKS.update_nodegroup_config(
            clusterName=CLUSTER,
            nodegroupName=NODEGROUP,
            scalingConfig={"desiredSize": min(desired + 1, maximum)},
        )
        return f"scaled {NODEGROUP} from {desired} to {min(desired + 1, maximum)}"
    except (BotoCoreError, ClientError) as error:
        LOGGER.warning("node group scaling failed: %s", error)
        return f"scaling failed: {error}"


def handler(event, context):
    alarm = parse_alarm(event)

    alarm_name = alarm.get("AlarmName") or alarm.get("alarmName") or "unknown-alarm"
    state = alarm.get("NewStateValue") or alarm.get("newStateValue") or "UNKNOWN"
    reason = alarm.get("NewStateReason") or alarm.get("newStateReason") or ""

    action = "no scaling needed"
    lowered = alarm_name.lower()
    if state == "ALARM" and "cost" in lowered:
        # Billing alarm (AWS/Billing EstimatedCharges). NEVER scale on cost:
        # the correct response is a human checking the lab budget page and, if
        # idle, tearing down the ephemeral stack.
        threshold = os.environ.get("COST_THRESHOLD_USD", "?")
        action = (
            f"COST ALERT: estimated charges above ${threshold} "
            f"(reason: {reason[:120]}) — check the lab budget now; "
            "tear down the ephemeral stack if the cluster is idle"
        )
    elif state == "ALARM" and "node-cpu" in lowered:
        action = scale_up_node_group()

    now = datetime.now(timezone.utc)
    stamp = now.strftime("%Y%m%dT%H%M%SZ")
    safe_name = re.sub(r"[^A-Za-z0-9._-]+", "_", alarm_name)[:80]

    record = {
        "id": f"{alarm_name}#{stamp}",
        "alarmName": alarm_name,
        "state": state,
        "reason": reason,
        "action": action,
        "cluster": CLUSTER,
        "nodeGroup": NODEGROUP,
        "receivedAt": now.isoformat(),
        "alarm": alarm,
    }
    body = json.dumps(record, default=str)

    DYNAMODB.put_item(
        TableName=TABLE,
        Item={
            "id": {"S": record["id"]},
            "alarmName": {"S": alarm_name},
            "state": {"S": state},
            "receivedAt": {"S": record["receivedAt"]},
            "action": {"S": action},
            "payload": {"S": body},
        },
    )

    S3.put_object(
        Bucket=BUCKET,
        Key=f"incidents/{stamp}-{safe_name}.json",
        Body=body.encode("utf-8"),
        ContentType="application/json",
    )

    LOGGER.info("stored incident %s (%s): %s", record["id"], state, action)
    return {"statusCode": 200, "body": json.dumps({"id": record["id"], "action": action})}
