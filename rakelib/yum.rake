namespace :yum do
  signing_dir = "out/yum"

  # rpms listed in the index in the current directory, or none if any part of the index is missing
  def indexed_rpms
    return [] unless File.exist?('repodata/repomd.xml')

    index_files = File.read('repodata/repomd.xml').scan(/<location href="([^"]+)"/).flatten
    return [] unless index_files.all? { |f| File.exist?(f) }

    primary = index_files.find { |f| f.include?('-primary.xml') }
    IO.popen(['zstd', '-dcf', primary], &:read).scan(/<location href="([^"]+)"/).flatten
  end

  desc "generate yum repository"
  task :createrepo, [:bucket_url] => 'gpg:setup' do |t, args|
    bucket_url = args[:bucket_url]

    raise "Please specify bucket url" unless bucket_url

    rm_rf signing_dir
    mkdir_p signing_dir

    sh("aws s3 sync #{'--no-progress' unless $stdin.tty?} --exclude='*' --include 'repodata/*' s3://#{bucket_url} #{signing_dir}")
    packages = packages_in_bucket(bucket_url, '.rpm')

    cd signing_dir do
      # packages are replaced when signing is re-run, so only trust index entries newer than the package
      indexed    = indexed_rpms
      up_to_date = indexed.select { |rpm| packages.key?(rpm) && packages[rpm] < File.mtime('repodata/repomd.xml') }
      added      = packages.keys - up_to_date
      removed    = indexed - up_to_date

      added.each { |rpm| sh("aws s3 cp #{'--no-progress' unless $stdin.tty?} s3://#{bucket_url}/#{rpm} #{rpm}") }
      File.write('added-rpms', added.join("\n"))

      createrepo = 'createrepo --database --update --unique-md-filenames --skip-stat --recycle-pkglist'
      sh("#{createrepo} #{removed.map { |rpm| "--excludes '#{rpm}'" }.join(' ')} .") if removed.any?
      sh("#{createrepo} --pkglist added-rpms .")
      raise 'Index does not match the packages in the bucket' unless indexed_rpms.sort == packages.keys.sort

      sh("gpg --batch --yes --default-key '#{GPG_SIGNING_ID}' --armor --detach-sign --sign --output repodata/repomd.xml.asc repodata/repomd.xml")
      sh("gpg --batch --yes --verify --default-key '#{GPG_SIGNING_ID}' repodata/repomd.xml.asc repodata/repomd.xml")
    end

    # yum repomd.xml (low cache ttl)
    sh("aws s3 sync #{'--no-progress' unless $stdin.tty?} #{signing_dir}/repodata s3://#{bucket_url}/repodata/ --delete --acl public-read --cache-control 'max-age=600' --exclude '*' --include 'repomd.xml*'")

    # rest of the yum metadata (high cache ttl)
    sh("aws s3 sync #{'--no-progress' unless $stdin.tty?} #{signing_dir}/repodata s3://#{bucket_url}/repodata/ --delete --acl public-read --cache-control 'max-age=31536000'")
  end
end
