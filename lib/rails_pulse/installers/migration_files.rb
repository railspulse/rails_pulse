# frozen_string_literal: true

module RailsPulse
  module Installers
    # Which of the gem's incremental migrations an app still has to copy.
    #
    # Copies carry a fresh timestamp, so files are matched by name. An install
    # migration written by the install or convert_to_migrations generator creates the
    # tables as they stand in that version and lists, one per comment line, the
    # incremental migrations whose changes they already include; those count as
    # present. The list is written once and never extended, so a migration
    # shipped later is still reported, whatever its timestamp.
    module MigrationFiles
      INSTALL_MIGRATION = /\A\d+_install_rails_pulse_tables\.rb\z/
      INCLUDES_LINE = /\A# rails_pulse:includes (\w+)\s*\z/

      # Filenames in gem_dir, in the gem's order, that no folder in host_dirs has
      # as a file or as a line in its install migration.
      def self.missing(gem_dir:, host_dirs:)
        present = host_dirs.flat_map do |dir|
          files = Dir.glob("*.rb", base: dir.to_s)
          installs = files.grep(INSTALL_MIGRATION)
          files.map { |file| name(file) } + installs.flat_map { |file| included_in(File.join(dir.to_s, file)) }
        end

        Dir.glob("*.rb", base: gem_dir.to_s).sort.reject { |file| present.include?(name(file)) }
      end

      # Every migration name in a folder, in filename order
      def self.names(dir)
        Dir.glob("*.rb", base: dir.to_s).sort.map { |file| name(file) }
      end

      # A migration's name without its timestamp or extension
      def self.name(filename)
        File.basename(filename, ".rb").sub(/\A\d+_/, "")
      end

      # Read as text: loading a host's migration would run its code.
      def self.included_in(path)
        File.foreach(path, chomp: true).filter_map { |line| line[INCLUDES_LINE, 1] }
      end
      private_class_method :included_in
    end
  end
end
