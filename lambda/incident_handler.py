import json
import os
import uuid
import boto3

ddb = boto3.resource("dynamodb")
s3 = boto3.client("s3")
eks = boto3.client("eks")


def handler(event, context):
    sns_record = event["Records"][0]["Sns"]
    alarm = json.loads(sns_record["Message"])

    incident = {
        "id": str(uuid.uuid4()),
        "ts": sns_record["Timestamp"],
        "alarm": alarm.get("AlarmName", "unknown"),
        "state": alarm.get("NewStateValue", "unknown"),
        "reason": alarm.get("NewStateReason", ""),
        "action": "none",
    }

    if incident["state"] == "ALARM":
        cluster = os.environ["CLUSTER"]
        nodegroup = os.environ["NODEGROUP"]
        try:
            resp = eks.describe_nodegroup(
                clusterName=cluster, nodegroupName=nodegroup
            )
            cfg = resp["nodegroup"]["scalingConfig"]
            if cfg["desiredSize"] < cfg["maxSize"]:
                new_size = cfg["desiredSize"] + 1
                eks.update_nodegroup_config(
                    clusterName=cluster,
                    nodegroupName=nodegroup,
                    scalingConfig={"desiredSize": new_size},
                )
                incident["action"] = f"scaled node group to {new_size}"
            else:
                incident["action"] = "already at max size"
        except Exception as err:
            incident["action"] = f"remediation failed: {str(err)[:200]}"

    ddb.Table(os.environ["TABLE"]).put_item(Item=incident)
    s3.put_object(
        Bucket=os.environ["BUCKET"],
        Key=f"incidents/{incident['id']}.json",
        Body=json.dumps(incident, indent=2),
        ContentType="application/json",
    )
    return incident