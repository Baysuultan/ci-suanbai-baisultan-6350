"""Object storage for attachments: local directory, Amazon S3 or Google Cloud Storage.

Credentials are never read here: boto3 and google-cloud-storage use their
default chains (instance role / service account / env), which is what the
project requires. boto3 also honours AWS_ENDPOINT_URL (moto, MinIO...).

Downloads go through short-lived links: `presigned_url()` returns an S3
presigned URL / GCS V4 signed URL. The local backend has no such feature and
returns None; the app then signs its own expiring link with SECRET_KEY.
"""

from datetime import timedelta
from pathlib import Path


def _disposition(filename: str | None) -> str:
    safe = (filename or "attachment").replace('"', "")
    return f'attachment; filename="{safe}"'


class LocalStorage:
    def __init__(self, directory: str):
        self.root = Path(directory)
        self.root.mkdir(parents=True, exist_ok=True)

    def put(self, key: str, data: bytes, content_type: str) -> None:
        path = self.root / key
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)

    def get(self, key: str) -> bytes:
        return (self.root / key).read_bytes()

    def check(self) -> bool:
        return self.root.is_dir()

    def presigned_url(self, key: str, filename: str | None, content_type: str | None, expires: int) -> str | None:
        return None


class S3Storage:
    def __init__(self, bucket: str):
        import boto3
        from botocore.config import Config

        self.bucket = bucket
        # SigV4 is required for presigned URLs on buckets with SSE-KMS and in newer regions.
        self.client = boto3.client("s3", config=Config(signature_version="s3v4"))

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.client.put_object(Bucket=self.bucket, Key=key, Body=data, ContentType=content_type)

    def get(self, key: str) -> bytes:
        return self.client.get_object(Bucket=self.bucket, Key=key)["Body"].read()

    def check(self) -> bool:
        try:
            self.client.head_bucket(Bucket=self.bucket)
            return True
        except Exception:
            return False

    def presigned_url(self, key: str, filename: str | None, content_type: str | None, expires: int) -> str:
        params = {"Bucket": self.bucket, "Key": key, "ResponseContentDisposition": _disposition(filename)}
        if content_type:
            params["ResponseContentType"] = content_type
        return self.client.generate_presigned_url("get_object", Params=params, ExpiresIn=expires)


class GCSStorage:
    def __init__(self, bucket: str):
        from google.cloud import storage

        self.bucket = storage.Client().bucket(bucket)

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.bucket.blob(key).upload_from_string(data, content_type=content_type)

    def get(self, key: str) -> bytes:
        return self.bucket.blob(key).download_as_bytes()

    def check(self) -> bool:
        try:
            return self.bucket.exists()
        except Exception:
            return False

    def presigned_url(self, key: str, filename: str | None, content_type: str | None, expires: int) -> str:
        return self.bucket.blob(key).generate_signed_url(
            version="v4",
            expiration=timedelta(seconds=expires),
            method="GET",
            response_disposition=_disposition(filename),
            response_type=content_type,
        )


def make_storage(backend: str, bucket: str):
    return {"local": LocalStorage, "s3": S3Storage, "gcs": GCSStorage}[backend](bucket)
