"""Object storage for attachments: local directory, Amazon S3 or Google Cloud Storage.

Credentials are never read here: boto3 and google-cloud-storage use their
default chains (instance role / service account / env), which is what the
project requires. boto3 also honours AWS_ENDPOINT_URL (moto, MinIO...).
"""

from pathlib import Path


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

    def presign(self, key: str, filename: str, expires: int) -> str | None:
        return None  # local files are streamed by the app itself


class S3Storage:
    def __init__(self, bucket: str):
        import boto3

        self.bucket = bucket
        # SigV4 + regional endpoint so presigned URLs work for new buckets
        from botocore.config import Config

        self.client = boto3.client("s3", config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}))

    def put(self, key: str, data: bytes, content_type: str) -> None:
        self.client.put_object(Bucket=self.bucket, Key=key, Body=data, ContentType=content_type)

    def get(self, key: str) -> bytes:
        return self.client.get_object(Bucket=self.bucket, Key=key)["Body"].read()

    def check(self) -> bool:
        try:
            # ListObjectsV2 on the app's own prefix, not HeadBucket: the node role only grants
            # s3:ListBucket with an s3:prefix condition, and HeadBucket carries no prefix.
            self.client.list_objects_v2(Bucket=self.bucket, Prefix="items/", MaxKeys=1)
            return True
        except Exception:
            return False

    def presign(self, key: str, filename: str, expires: int) -> str | None:
        """Short-lived GET URL: the browser downloads straight from S3, the bucket stays private."""
        return self.client.generate_presigned_url(
            "get_object",
            Params={
                "Bucket": self.bucket,
                "Key": key,
                "ResponseContentDisposition": f'inline; filename="{filename}"',
            },
            ExpiresIn=expires,
        )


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

    def presign(self, key: str, filename: str, expires: int) -> str | None:
        from datetime import timedelta

        return self.bucket.blob(key).generate_signed_url(expiration=timedelta(seconds=expires), version="v4")


def make_storage(backend: str, bucket: str):
    return {"local": LocalStorage, "s3": S3Storage, "gcs": GCSStorage}[backend](bucket)
