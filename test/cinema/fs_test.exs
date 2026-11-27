defmodule Cinema.FSTest do
  use ExUnit.Case, async: true

  @moduletag :tmp_dir

  test "usage adds up the files under a folder without following links", %{tmp_dir: dir} do
    File.mkdir_p!(Path.join(dir, "a/b"))
    File.write!(Path.join(dir, "a/one"), :binary.copy("x", 300))
    File.write!(Path.join(dir, "a/b/two"), :binary.copy("x", 200))
    File.write!(Path.join(dir, "outside"), :binary.copy("x", 5000))
    File.ln_s!(Path.join(dir, "outside"), Path.join(dir, "a/link"))

    assert Cinema.FS.usage(Path.join(dir, "a")) == 500
    assert Cinema.FS.usage(Path.join(dir, "a/one")) == 300
    assert Cinema.FS.usage(Path.join(dir, "missing")) == 0
  end
end
