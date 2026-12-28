import json
import os
import boto3

dynamodb = boto3.resource("dynamodb")
table = dynamodb.Table(os.environ["TABLE_NAME"])


def lambda_handler(event, context):
    params = event.get("pathParameters") or {}
    scene_token = params.get("token")
    if not scene_token:
        return {
            "statusCode": 400,
            "headers": {"content-type": "application/json"},
            "body": json.dumps({"error": "missing token"}),
        }

    resp = table.get_item(Key={"PK": f"SCENE#{scene_token}", "SK": "META"})
    item = resp.get("Item")
    if not item:
        return {
            "statusCode": 404,
            "headers": {"content-type": "application/json"},
            "body": json.dumps({"error": "scene not found", "token": scene_token}),
        }

    return {
        "statusCode": 200,
        "headers": {"content-type": "application/json"},
        "body": json.dumps(item, default=str),
    }