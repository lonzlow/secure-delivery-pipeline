# Deliberately unsafe, to prove the Checkov gate blocks it. Do not merge.
resource "aws_s3_bucket" "proof_unsafe" {
  bucket = "sdp-proof-unsafe-bucket"
}

resource "aws_s3_bucket_acl" "proof_unsafe" {
  bucket = aws_s3_bucket.proof_unsafe.id
  acl    = "public-read"
}
