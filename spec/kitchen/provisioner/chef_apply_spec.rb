#
# Author:: SAWANOBORI Yukihiko <sawanoboriyu@higanworks.com>)
#
# Copyright (C) 2015, HiganWorks LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

require_relative "../../spec_helper"

require "kitchen"
require "json"
require "kitchen/provisioner/chef_apply"

describe Kitchen::Provisioner::ChefApply do
  let(:logged_output)   { StringIO.new }
  let(:logger)          { Logger.new(logged_output) }
  let(:platform)        { stub(os_type: nil) }
  let(:suite)           { stub(name: "fries") }

  let(:config) do
    { test_base_path: "/b", kitchen_root: "/r" }
  end

  let(:instance) do
    stub(
      name: "coolbeans",
      logger: logger,
      suite: suite,
      platform: platform
    )
  end

  let(:provisioner) do
    Kitchen::Provisioner::ChefApply.new(config).finalize_config!(instance)
  end

  it "provisioner api_version is 2" do
    _(provisioner.diagnose_plugin[:api_version]).must_equal 2
  end

  it "plugin_version is set to Kitchen::VERSION" do
    _(provisioner.diagnose_plugin[:version]).must_equal Kitchen::VERSION
  end

  describe "enterprise gem delegation" do
    before do
      Kitchen::Provisioner::ChefBase.instance_variable_set(:@enterprise_gem_checked, false)
      Kitchen::Provisioner::ChefBase.instance_variable_set(:@enterprise_gem, nil)
    end

    it "uses standard implementation when no enterprise gem is available" do
      Gem::Specification.singleton_class.any_instance.stubs(:find_by_name).with("kitchen-chef-enterprise").raises(Gem::LoadError)
      Gem::Specification.singleton_class.any_instance.stubs(:find_by_name).with("kitchen-cinc").raises(Gem::LoadError)

      provisioner = Kitchen::Provisioner::ChefApply.new(config).finalize_config!(instance)
      _(provisioner).must_be_instance_of Kitchen::Provisioner::ChefApply
    end

    it "falls back to standard implementation when enterprise gem fails to load" do
      mock_spec = stub("gem_spec")
      Gem::Specification.singleton_class.any_instance.stubs(:find_by_name).with("kitchen-chef-enterprise").returns(mock_spec)
      Kitchen::Provisioner::ChefApply.stubs(:require).raises(LoadError.new("cannot load"))

      provisioner = Kitchen::Provisioner::ChefApply.new(config).finalize_config!(instance)
      _(provisioner).must_be_instance_of Kitchen::Provisioner::ChefApply
    end
  end

  describe "default config" do
    it "sets :chef_apply_path to a path using :chef_omnibus_root" do
      config[:chef_omnibus_root] = "/nice/place"

      _(provisioner[:chef_apply_path]).must_equal "/nice/place/bin/chef-apply"
    end
  end

  describe "#create_sandbox" do
    before do
      @root = Dir.mktmpdir
      config[:kitchen_root] = @root
      config[:test_base_path] = @root
    end

    after do
      FileUtils.remove_entry(@root)
      begin
        provisioner.cleanup_sandbox
      rescue Errno::ENOENT, Kitchen::ClientError
        # sandbox was never created
      end
    end

    def sandbox_path(path)
      Pathname.new(provisioner.sandbox_path).join(path)
    end

    it "creates a sandbox directory" do
      provisioner.create_sandbox

      _(File.directory?(provisioner.sandbox_path)).must_equal true
    end

    it "logs a message on info" do
      provisioner.create_sandbox

      _(logged_output.string).must_match info_line("Preparing files for transfer")
    end

    it "creates a dna.json with the run list and attributes" do
      config[:run_list] = %w{recipe1 recipe2}
      config[:attributes] = { "chef" => "apply" }
      provisioner.create_sandbox

      _(sandbox_path("dna.json").file?).must_equal true
      _(JSON.parse(IO.read(sandbox_path("dna.json")))).must_equal(
        { "chef" => "apply", "run_list" => %w{recipe1 recipe2} }
      )
    end

    it "copies the apply directory into the sandbox" do
      FileUtils.mkdir_p("#{@root}/apply")
      File.open("#{@root}/apply/recipe1.rb", "wb") do |file|
        file.write("log 'hello'")
      end
      provisioner.create_sandbox

      _(sandbox_path("apply/recipe1.rb").file?).must_equal true
      _(IO.read(sandbox_path("apply/recipe1.rb"))).must_equal "log 'hello'"
    end

    it "does not stage cookbooks, data bags, or roles" do
      provisioner.create_sandbox

      _(Dir.children(provisioner.sandbox_path).sort).must_equal %w{dna.json}
    end
  end

  describe "#run_command" do
    before do
      config[:run_list] = %w{appry_recipe1 appry_recipe2}
    end

    let(:cmd) { provisioner.run_command }

    describe "for bourne shells" do
      before { platform.stubs(:shell_type).returns("bourne") }

      it "uses bourne shell" do
        _(cmd).must_match(/\Ash -c '$/)
        _(cmd).must_match(/'\Z/)
      end

      it "uses sudo for chef-apply when configured" do
        config[:chef_omnibus_root] = "/c"
        config[:sudo] = true

        _(cmd).must_match regexify("sudo -E /c/bin/chef-apply apply/appry_recipe1.rb ", :partial_line)
        _(cmd).must_match regexify("sudo -E /c/bin/chef-apply apply/appry_recipe2.rb ", :partial_line)
      end

      it "does not use sudo for chef-apply when configured" do
        config[:chef_omnibus_root] = "/c"
        config[:sudo] = false

        _(cmd).must_match regexify("chef-apply apply/appry_recipe1.rb ", :partial_line)
        _(cmd).must_match regexify("chef-apply apply/appry_recipe2.rb ", :partial_line)
        _(cmd).wont_match regexify("sudo -E /c/bin/chef-apply ")
      end

      it "sets log level flag on chef-apply to auto by default" do
        _(cmd).must_match regexify(" --log_level auto", :partial_line)
      end

      it "set log level flag for custom level" do
        config[:log_level] = :extreme

        _(cmd).must_match regexify(" --log_level extreme", :partial_line)
      end

      it "sets no color flag on chef-apply" do
        _(cmd).must_match regexify(" --no-color", :partial_line)
      end

      it "accepts the chef license" do
        config[:chef_license] = "accept-no-persist"

        _(cmd).must_match regexify(" --chef-license accept-no-persist", :partial_line)
      end
    end
  end

  def regexify(str, line = :whole_line)
    r = Regexp.escape(str)
    r = "^\s*#{r}$" if line == :whole_line
    Regexp.new(r)
  end

  def info_line(msg)
    /^I, .* : #{Regexp.escape(msg)}$/
  end

end
