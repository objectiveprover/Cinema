defmodule Cinema.CLITest do
  use ExUnit.Case, async: true

  alias Cinema.CLI

  @moduletag :tmp_dir

  defp output({code, out, err}), do: {code, IO.iodata_to_binary(out), IO.iodata_to_binary(err)}

  describe "serviceman-info" do
    test "reports a null port before the first start", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      File.write!(path, Cinema.Config.template())

      info = JSON.decode!(CLI.service_info(path))

      assert info["serviceman_info"] == 1
      assert info["caddyman_info"] == 1
      assert info["name"] == "cinema"
      assert info["args"] == ["serve"]
      assert info["port"] == nil
      assert info["health_path"] == "/healthz"
      assert info["env_file"] == "~/.secrets/cinema.env"
      assert info["proxy"] == %{"https" => true, "trusted_only" => true, "redirect_root" => ""}
    end

    test "reports the assigned port, and works without a config", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      assert JSON.decode!(CLI.service_info(path))["port"] == nil

      File.write!(path, ~s({"version": 1, "media_dir": "~/Media", "port": 20003}))
      assert JSON.decode!(CLI.service_info(path))["port"] == 20_003
    end

    test "both names print the same JSON" do
      assert CLI.run(["serviceman-info"]) == CLI.run(["caddyman-info"])
      assert {0, out, ""} = output(CLI.run(["serviceman-info"]))
      assert String.starts_with?(out, ~s({"serviceman_info":1,"caddyman_info":1,"name":"cinema"))
    end
  end

  describe "config" do
    test "version says when the config is missing, current or out of date", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      assert {0, out, _} = output(CLI.run(["config", "version", path]))
      assert out =~ "does not exist"

      File.write!(path, Cinema.Config.template())
      assert {0, out, _} = output(CLI.run(["config", "version", path]))
      assert out =~ "version 1 (current: 1)"

      File.write!(path, ~s({"version": 0, "media_dir": "~/Media", "port": 0}))
      assert {0, out, _} = output(CLI.run(["config", "version", path]))
      assert out =~ "out of date"
    end

    test "update creates and then reports up to date", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      assert {0, out, _} = output(CLI.run(["config", "update", path]))
      assert out =~ "created"
      assert {0, out, _} = output(CLI.run(["config", "update", path]))
      assert out =~ "up to date"
    end

    test "template prints the default config" do
      assert {0, out, ""} = output(CLI.run(["config", "template"]))
      assert out == Cinema.Config.template()
    end
  end

  test "env-file status names missing variables only", %{tmp_dir: dir} do
    example = Path.join(dir, "example")
    file = Path.join(dir, "env")
    File.write!(example, "A=\nB=\n")
    File.write!(file, "A=very-secret\n")

    assert {0, out, ""} = output(CLI.run(["env-file", "status", example, file]))
    assert out =~ "missing: B"
    refute out =~ "very-secret"
  end

  test "unknown commands exit 2 with usage" do
    assert {2, "", err} = output(CLI.run(["nope"]))
    assert err =~ "usage"
  end
end
