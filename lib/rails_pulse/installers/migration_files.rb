# frozen_string_literal: true

module RailsPulse
  module Installers
    module MigrationFiles
      # Copies get fresh timestamps. A fresh install covers the same changes
      # in one migration whose list stays fixed when upgrade refreshes the schema.
      def self.missing(gem_dir:, host_dirs:)
        covered = host_dirs.flat_map do |dir|
          files = Dir.glob("*.rb", base: dir)
          installs = files.grep(/\A\d+_install_rails_pulse_tables\.rb\z/)
          files + installs.flat_map { |file| included_migrations(File.join(dir, file)) }
        end

        names = covered.map { |file| without_timestamp(file) }
        Dir.glob("*.rb", base: gem_dir).reject { |file| names.include?(without_timestamp(file)) }
      end

      def self.without_timestamp(filename)
        filename.sub(/\A\d+_/, "")
      end

      # Read the generated comments without executing host migration code.
      def self.included_migrations(path)
        File.foreach(path, chomp: true).filter_map { |line| line[/\A# rails_pulse:includes (\w+\.rb)\z/, 1] }
      end
      private_class_method :included_migrations
    end
  end
end
