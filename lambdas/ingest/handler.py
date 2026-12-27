import json
import os
import boto3

s3 = boto3.client("s3")
dynamodb = boto3.resource("dynamodb")

TABLE_NAME = os.environ["TABLE_NAME"]
table = dynamodb.Table(TABLE_NAME)


def lambda_handler(event, context):
    records = event.get("Records", [])
    written = 0

    for record in records:
        bucket = record["s3"]["bucket"]["name"]
        key = record["s3"]["object"]["key"]

        obj = s3.get_object(Bucket=bucket, Key=key)

        if key.endswith("scene.json"):
            scenes = json.loads(obj["Body"].read().decode("utf-8"))
            with table.batch_writer() as batch:
                for scene in scenes:
                    scene_token = scene.get("token")
                    log_token = scene.get("log_token")
                    if not scene_token or not log_token:
                        continue
                    batch.put_item(
                        Item={
                            "PK": f"SCENE#{scene_token}",
                            "SK": "META",
                            "GSI1PK": f"LOG#{log_token}",
                            "GSI1SK": f"SCENE#{scene_token}",
                            "name": scene.get("name", ""),
                            "description": scene.get("description", ""),
                            "nbr_samples": scene.get("nbr_samples", 0),
                        }
                    )
                    written += 1

        elif key.endswith("log.json"):
            logs = json.loads(obj["Body"].read().decode("utf-8"))
            with table.batch_writer() as batch:
                for log in logs:
                    log_token = log.get("token")
                    if not log_token:
                        continue
                    batch.put_item(
                        Item={
                            "PK": f"LOG#{log_token}",
                            "SK": "META",
                            "logfile": log.get("logfile", ""),
                            "vehicle": log.get("vehicle", ""),
                            "date_captured": log.get("date_captured", ""),
                            "location": log.get("location", ""),
                        }
                    )
                    written += 1

    return {"statusCode": 200, "scenes_written": written}