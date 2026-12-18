# Deliberately unsafe: public-read ACL and no encryption. Checkov must block it.
resource "aws_s3_bucket" "unsafe" {
  bucket = "sdp-unsafe-fixture"
  acl    = "public-read"
}
