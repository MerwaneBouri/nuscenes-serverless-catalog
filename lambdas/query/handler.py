import base64
import json
import os
import boto3
from boto3.dynamodb.conditions import Attr, Key

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])
s3_client = boto3.client("s3")
MEDIA_BUCKET = os.environ.get("MEDIA_BUCKET", "")

def _presign_cam_front(key: str | None) -> str | None:
    if not key or not MEDIA_BUCKET:
        return None
    return s3_client.generate_presigned_url(
        "get_object",
        Params={"Bucket": MEDIA_BUCKET, "Key": key},
        ExpiresIn=300,
    )

def _encode_cursor(key):
    if not key:
        return None
    raw = json.dumps(key, separators=(",", ":")).encode("utf-8")
    return base64.urlsafe_b64encode(raw).decode("ascii")


def _decode_cursor(token):
    if not token:
        return None
    raw = base64.urlsafe_b64decode(token.encode("ascii"))
    return json.loads(raw.decode("utf-8"))


def lambda_handler(event, context):
    path_params = event.get("pathParameters") or {}
    qs = event.get("queryStringParameters") or {}
    log_token = path_params.get("token")

    # Cas 1 : route existante GET /logs/{token}/scenes
    if log_token:
        resp = table.query(
            IndexName="GSI1",
            KeyConditionExpression=Key("GSI1PK").eq(f"LOG#{log_token}"),
        )
        items = resp.get("Items", [])
        return {
            "statusCode": 200,
            "headers": {"content-type": "application/json"},
            "body": json.dumps(
                {"log_token": log_token, "count": len(items), "items": items},
                default=str,
            ),
        }

    # Cas 2 : nouvelle route GET /scenes
    limit = max(1, min(int(qs.get("limit", "20")), 50))
    kwargs = {
        "Limit": limit,
        "FilterExpression": Attr("PK").begins_with("SCENE#") & Attr("SK").eq("META"),
    }
    cursor = _decode_cursor(qs.get("next_token"))
    if cursor:
        kwargs["ExclusiveStartKey"] = cursor

    resp = table.scan(**kwargs)
    scenes = []
    for item in resp.get("Items", []):
        pk = str(item.get("PK", ""))
        gsi1pk = str(item.get("GSI1PK", ""))
        scenes.append(
{
                "scene_token": pk.removeprefix("SCENE#"),
                "name": item.get("name"),
                "log_token": gsi1pk.removeprefix("LOG#") if gsi1pk.startswith("LOG#") else None,
                "description": item.get("description"),
                "first_cam_front_url": _presign_cam_front(item.get("first_cam_front_key")),
            }
        )

    return {
        "statusCode": 200,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(
            {
                "items": scenes,
                "next_token": _encode_cursor(resp.get("LastEvaluatedKey")),
            },
            default=str,
        ),
    }