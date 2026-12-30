namespace :apt do
  signing_dir = "out/apt"

  desc "generate apt repository"
  task :createrepo, [:bucket_url] => 'gpg:setup' do |t, args|
    require 'deb/s3'
    require 'deb/s3/manifest'

    bucket_url = args[:bucket_url]

    raise "Please specify bucket url" unless bucket_url

    rm_rf signing_dir
    mkdir_p signing_dir

    sh("aws s3 sync #{'--no-progress' unless $stdin.tty?} --exclude='*' --include 'Packages' s3://#{bucket_url} #{signing_dir}")
    debs = packages_in_bucket(bucket_url, '.deb')

    cd signing_dir do
      # create the package manifest, reading only packages added or replaced since it was last published
      manifest = Deb::S3::Manifest.new
      if File.exist?('Packages')
        manifest = Deb::S3::Manifest.parse_packages(File.read('Packages'))
        manifest.packages.select! { |p| debs.key?(p.url_filename(nil)) && debs[p.url_filename(nil)] < File.mtime('Packages') }
      end

      (debs.keys - manifest.packages.map { |p| p.url_filename(nil) }).each do |deb|
        sh("aws s3 cp #{'--no-progress' unless $stdin.tty?} s3://#{bucket_url}/#{deb} #{deb}")
        manifest.packages << Deb::S3::Package.parse_file(deb).tap { |p| p.url_filename = deb }
        rm deb
      end
      File.write('Packages', manifest.generate)
      sh("gzip -9 --keep -- Packages")
      sh("bzip2 -9 --keep -- Packages")

      # Generate the `Release` and `InRelease` files and corresponding gpg keys
      sh("apt-ftparchive release . > Release")
      sh("gpg --default-key '#{GPG_SIGNING_ID}' --digest-algo sha512 --clearsign --output InRelease Release")
      sh("gpg --default-key '#{GPG_SIGNING_ID}' --digest-algo sha512 --armor --detach-sign --sign --output Release.gpg Release")
      sh("gpg --verify --default-key '#{GPG_SIGNING_ID}' Release.gpg Release")
      sh("gpg --armor --export '#{GPG_SIGNING_ID}' > GOCD-GPG-KEY.asc")
    end

    %w(GOCD-GPG-KEY.asc InRelease Packages Packages.bz2 Packages.gz Release Release.gpg).each do |f|
      # low cache ttl
      sh("aws s3 cp #{'--no-progress' unless $stdin.tty?} #{signing_dir}/#{f} s3://#{bucket_url}/#{f} --acl public-read --cache-control 'max-age=600'")
    end
  end
end
