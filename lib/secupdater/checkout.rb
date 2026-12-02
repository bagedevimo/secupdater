module Secupdater
  # Reads and writes files in the repo checkout (the working directory). With
  # --executor=docker, a sidecar running the repo's code can change any of
  # them, e.g. make Gemfile.lock a symlink to /proc/1/environ, so that what
  # secupdater reads, and commits to an MR branch, is the GitLab token. So it
  # refuses symlinks, anything but regular files, and paths outside the
  # checkout.
  module Checkout
    # nil if the file doesn't exist
    def self.read(path)
      full = resolve(path)
      File.open(full, File::RDONLY | File::NOFOLLOW | File::NONBLOCK, encoding: "UTF-8") do |file|
        raise Secupdater::Error, "Won't read #{path} from the checkout, as it isn't a regular file" unless file.stat.file?

        file.read
      end
    rescue Errno::ENOENT
      nil
    rescue Errno::ELOOP
      raise Secupdater::Error, "Won't read #{path} from the checkout, as it's a symlink"
    end

    def self.write(path, content)
      File.open(resolve(path), File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW | File::NONBLOCK) do |file|
        raise Secupdater::Error, "Won't write #{path} in the checkout, as it isn't a regular file" unless file.stat.file?

        file.write(content)
      end
    rescue Errno::ELOOP
      raise Secupdater::Error, "Won't write #{path} in the checkout, as it's a symlink"
    end

    # Removes a symlink itself, never what it points to
    def self.delete(path)
      File.delete(resolve(path))
    rescue Errno::ENOENT
      nil
    end

    # The path's directory with symlinks resolved must be in the checkout. The
    # file itself is opened with O_NOFOLLOW, so it can't be swapped for a
    # symlink after this check.
    def self.resolve(path)
      root = File.realpath(Dir.pwd)
      full = File.expand_path(path, root)
      dir = File.realpath(File.dirname(full))

      unless dir == root || dir.start_with?("#{root}/")
        raise Secupdater::Error, "Won't use #{path}, as it's outside the checkout (#{root})"
      end

      File.join(dir, File.basename(full))
    end
    private_class_method :resolve
  end
end
