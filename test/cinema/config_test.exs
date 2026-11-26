defmodule Cinema.ConfigTest do
  use ExUnit.Case, async: true

  alias Cinema.Config

  @moduletag :tmp_dir

  test "the template's version is the version the program expects" do
    assert JSON.decode!(Config.template())["version"] == Config.current_version()
  end

  test "load fills missing settings from the template and expands ~", %{tmp_dir: dir} do
    path = Path.join(dir, "config.json")
    File.write!(path, ~s({"version": 1, "media_dir": "~/Films"}))

    assert {:ok, %{port: 0, media_dir: media_dir}} = Config.load(path)
    assert media_dir == Path.join(System.user_home!(), "Films")
  end

  test "load rejects bad values with a readable reason", %{tmp_dir: dir} do
    path = Path.join(dir, "config.json")
    File.write!(path, ~s({"version": 1, "media_dir": "~/Media", "port": "x"}))
    assert {:error, reason} = Config.load(path)
    assert reason =~ "port"
  end

  describe "update" do
    test "creates a missing config from the template", %{tmp_dir: dir} do
      path = Path.join(dir, "sub/config.json")
      assert {:created, 1} = Config.update(path)
      assert File.read!(path) == Config.template()
    end

    test "leaves an up-to-date file byte for byte", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      text = ~s({\n    "port": 20001,\n    "media_dir": "/srv/media",\n    "version": 1\n}\n)
      File.write!(path, text)

      assert {:unchanged, 1} = Config.update(path)
      assert File.read!(path) == text
    end

    test "adds missing settings without touching existing ones", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      File.write!(path, ~s({\n    "media_dir": "/srv/media",\n    "version": 0\n}\n))

      assert {:updated, 0, 1, ["port"]} = Config.update(path)

      assert File.read!(path) ==
               ~s({\n    "media_dir": "/srv/media",\n    "version": 1,\n    "port": 0\n}\n)
    end
  end

  describe "put_port" do
    test "changes only the port value", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      text = ~s({\n  "version": 1,\n  "port":   0,\n  "media_dir": "~/Media"\n}\n)
      File.write!(path, text)

      assert :ok = Config.put_port(path, 20_004)
      assert File.read!(path) == String.replace(text, "0,", "20004,")
    end

    test "adds the port when the file has none", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      File.write!(path, ~s({"version": 1, "media_dir": "~/Media"}))

      assert :ok = Config.put_port(path, 20_000)
      assert {:ok, %{"port" => 20_000, "media_dir" => "~/Media"}} = Config.read(path)
    end

    test "refuses an edit it can't verify", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      text = ~s({"other": {"port": 1}, "version": 1, "media_dir": "~/Media", "port": 0})
      File.write!(path, text)

      assert {:error, reason} = Config.put_port(path, 20_000)
      assert reason =~ "by hand"
      assert File.read!(path) == text
    end

    test "keeps the file's permissions", %{tmp_dir: dir} do
      path = Path.join(dir, "config.json")
      File.write!(path, Config.template())
      File.chmod!(path, 0o600)

      assert :ok = Config.put_port(path, 20_000)
      assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    end
  end

  test "carry_port copies an assigned port into a fresh config", %{tmp_dir: dir} do
    old = Path.join(dir, "old.json")
    new = Path.join(dir, "new.json")
    File.write!(old, ~s({"version": 1, "media_dir": "~/Media", "port": 20007}))
    File.write!(new, Config.template())

    assert :ok = Config.carry_port(old, new)
    assert {:ok, %{"port" => 20_007}} = Config.read(new)
  end
end
