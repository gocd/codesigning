# Paths (relative to the bucket url) and upload times of all packages with the given extension
def packages_in_bucket(bucket_url, extension)
  require 'aws-sdk-s3'

  bucket, folder = bucket_url.split('/', 2)
  root           = folder ? "#{folder}/" : ''

  packages = Aws::S3::Client.new(region: 'us-east-1')
    .list_objects_v2(bucket: bucket, prefix: "#{root}binaries/")
    .flat_map(&:contents)
    .select { |object| object.key.end_with?(extension) }
    .to_h { |object| [object.key.delete_prefix(root), object.last_modified] }

  raise "Unable to find any #{extension} packages in #{bucket_url}" if packages.empty?
  packages
end
