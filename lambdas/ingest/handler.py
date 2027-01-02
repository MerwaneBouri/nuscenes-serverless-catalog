import json
import os
import boto3

s3 = boto3.client("s3")
dynamodb = boto3.resource("dynamodb")

TABLE_NAME = os.environ["TABLE_NAME"]
MEDIA_BUCKET = os.environ.get("MEDIA_BUCKET", "nuscene-meta-bucket-264524063905")
MEDIA_PREFIX = os.environ.get("MEDIA_PREFIX", "media/v1.0-mini")
table = dynamodb.Table(TABLE_NAME)


def _read_json(bucket: str, key: str):
    obj = s3.get_object(Bucket=bucket, Key=key)
    return json.loads(obj["Body"].read().decode("utf-8"))


def _backfill_cam_front(bucket: str, prefix: str) -> dict:
    scenes = _read_json(bucket, "v1.0-mini/scene.json")
    sample_data_list = _read_json(bucket, f"{prefix}/sample_data.json")

    cam_front_by_sample: dict[str, dict] = {}
    for sd in sample_data_list:
        filename = (sd.get("filename") or "").lstrip("/")
        if "samples/CAM_FRONT/" not in filename:
            continue
        sample_token = sd.get("sample_token")
        if not sample_token:
            continue
        current = cam_front_by_sample.get(sample_token)
        if current is None or (sd.get("is_key_frame") and not current.get("is_key_frame")):
            cam_front_by_sample[sample_token] = sd

    updated = 0
    missing_in_map = 0
    for scene in scenes:
        scene_token = scene.get("token")
        first_sample_token = scene.get("first_sample_token")
        if not scene_token or not first_sample_token:
            continue

        sd = cam_front_by_sample.get(first_sample_token)
        if not sd or not sd.get("filename"):
            missing_in_map += 1
            continue

        filename = sd["filename"].lstrip("/")
        media_key = filename if filename.startswith(f"{prefix}/") else f"{prefix}/{filename}"

        table.update_item(
            Key={"PK": f"SCENE#{scene_token}", "SK": "META"},
            UpdateExpression="SET first_cam_front_key = :k",
            ExpressionAttributeValues={":k": media_key},
        )
        updated += 1

    return {
        "scenes_total": len(scenes),
        "cam_front_samples": len(cam_front_by_sample),
        "missing_in_map": missing_in_map,
        "scenes_updated": updated,
    }


def lambda_handler(event, context):
    if (event or {}).get("action") == "backfill_cam_front":
        bucket = event.get("bucket") or MEDIA_BUCKET
        prefix = (event.get("prefix") or MEDIA_PREFIX).strip("/")
        updated = _backfill_cam_front(bucket, prefix)
        return {"statusCode": 200, "action": "backfill_cam_front", "scenes_updated": updated}

    records = (event or {}).get("Records", [])
    written = 0

    for record in records:
        bucket = record["s3"]["bucket"]["name"]
        key = record["s3"]["object"]["key"]

        if key.endswith("scene.json"):
            scenes = _read_json(bucket, key)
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
            logs = _read_json(bucket, key)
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