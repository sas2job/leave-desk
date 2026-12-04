require "test_helper"
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

class PrepareProductionDatabaseTest < ActiveSupport::TestCase
  test "PostgreSQL entrypoint rejects empty and legacy bootstrap passwords before starting" do
    database = YAML.load_file(Rails.root.join("deploy/compose.yml")).fetch("services").fetch("db")
    shell, options, logic, argument_zero = database.fetch("entrypoint")
    command = [ shell, options, logic.gsub("$$", "$"), argument_zero, *database.fetch("command") ]

    Dir.mktmpdir("leave-desk-postgres-entrypoint") do |directory|
      write_stub(File.join(directory, "docker-entrypoint.sh"), 'printf "%s\n" "$*"')
      environment = { "PATH" => "#{directory}:#{ENV.fetch('PATH')}" }
      [ "", "generate-a-random-password", "generate-another-random-password" ].each do |placeholder|
        stdout, stderr, status = Open3.capture3(environment.merge("POSTGRES_PASSWORD" => placeholder), *command)
        assert_equal 1, status.exitstatus
        assert_empty stdout
        assert_includes stderr, "Set a bootstrap database password"
      end

      stdout, stderr, status = Open3.capture3(environment.merge("POSTGRES_PASSWORD" => "bootstrap-test"), *command)
      assert status.success?, stderr
      assert_equal "postgres\n", stdout
    end
  end

  test "database preparation rejects either legacy password before running rails" do
    script = Rails.root.join("bin/prepare-production-database").to_s
    environment = {
      "RAILS_ENV" => "production",
      "LEAVE_DESK_BOOTSTRAP_DATABASE_PASSWORD" => "bootstrap-test",
      "LEAVE_DESK_RUNTIME_DATABASE_PASSWORD" => "runtime-test"
    }

    %w[BOOTSTRAP RUNTIME].each do |role|
      _output, error, status = Open3.capture3(environment.merge(
        "LEAVE_DESK_#{role}_DATABASE_PASSWORD" => "generate-a-random-password"), "bash", script, chdir: "/tmp")

      assert_equal 1, status.exitstatus
      assert_includes error, "Set real bootstrap and runtime database passwords"
    end
  end
  test "seeds reference calendars before granting runtime access" do
    Dir.mktmpdir("leave-desk-prepare-database") do |directory|
      bin_directory = File.join(directory, "bin")
      FileUtils.mkdir_p(bin_directory)
      FileUtils.cp(Rails.root.join("bin/prepare-production-database"), bin_directory)
      calls = File.join(directory, "calls")
      write_stub(File.join(bin_directory, "rails"), 'printf "rails %s\n" "$*" >> "$CALLS"')
      write_stub(File.join(bin_directory, "psql"), 'printf "psql\n" >> "$CALLS"')

      _stdout, stderr, status = Open3.capture3({
        "RAILS_ENV" => "production",
        "LEAVE_DESK_BOOTSTRAP_DATABASE_PASSWORD" => "bootstrap-test",
        "LEAVE_DESK_RUNTIME_DATABASE_PASSWORD" => "runtime-test",
        "PATH" => "#{bin_directory}:#{ENV.fetch('PATH')}",
        "CALLS" => calls
      }, "bash", File.join(bin_directory, "prepare-production-database"), chdir: directory)

      assert status.success?, stderr
      assert_equal [ "rails db:prepare", "rails db:seed" ], File.readlines(calls, chomp: true).first(2)
      assert_equal 4, File.readlines(calls).count { |line| line.start_with?("psql") }
    end
  end

  private

  def write_stub(path, command)
    File.write(path, "#!/bin/sh\n#{command}\n")
    File.chmod(0o700, path)
  end
end
