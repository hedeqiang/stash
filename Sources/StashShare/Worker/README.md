# Private storage and optional R2 short links

Stash starts with sharing off. Use a dedicated **private** bucket, never a public file host. Grant the Mac access to upload and download objects in that bucket only. A share uploads the flattened image or recording after confirmation. It never uploads the history database, layers or original filename.

In Settings → Cloud enter the S3 API origin, bucket, region, access key ID and secret. For Amazon S3 use a regional service origin such as `https://s3.us-west-2.amazonaws.com` and its region. For R2 use `https://<account>.r2.cloudflarestorage.com` and region `auto`. The client uses path-style requests, long-lived key pairs and a single PUT. Keep the file within the provider's single-request size limit. Save, enable sharing and select a duration when sharing a file. The duration starts at upload.

Without a Worker, the copied URL is a [Signature V4 signed GET](https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sigv4-query-string-auth.html). A URL includes the access key identifier, never the secret key. Anyone with a link can download its object until expiry. Delete the object from the bucket to revoke the link earlier. Set a lifecycle rule for the `stash/` prefix after the maximum link lifetime of seven days. Expiration doesn't remove objects from storage or revoke downloaded copies.

## Optional shorter URLs for R2

1. Keep the R2 bucket private. Set its exact name under `r2_buckets` in `wrangler.jsonc`. The Worker needs only this [bucket binding](https://developers.cloudflare.com/r2/api/workers/workers-api-reference/). Keep S3 keys on the Mac.
2. Run `node --test worker.test.mjs` in this directory. Deploy the module and configuration to your own Cloudflare account through Workers Builds or Wrangler. Use an HTTPS hostname dedicated to this Worker. Disable any URL logging, analytics or caching rules on that route. Treat paths as bearer credentials.
3. Set the Worker origin, for example `https://downloads.example.org`, under Short links in Stash. Keep the R2 API endpoint and region unchanged. Do not put the bucket name in either origin.

The Worker only accepts GET and HEAD for a generated expiring object in the configured bucket. It streams downloads and does not issue any signed redirects. Altering the expiry addresses another object. Changing the Worker setting affects new links. A previously shared link remains usable until expiry or object deletion.
