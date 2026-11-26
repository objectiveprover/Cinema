defmodule Cinema.EnvFileTest do
  use ExUnit.Case, async: true

  alias Cinema.EnvFile

  @example """
  # Header comment.

  # The first secret.
  A=
  # The second secret,
  # over two lines.
  B=
  C=
  """

  test ".env.example lists exactly the secrets the program reads" do
    assert Enum.sort(EnvFile.names(File.read!(".env.example"))) == Enum.sort(Cinema.Env.names())
  end

  test "the program reads secrets only through Cinema.Env" do
    allowed = ~w(CINEMA_CONFIG XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME PHX_SERVER)

    read =
      Path.wildcard("lib/**/*.ex")
      |> Enum.flat_map(
        &Regex.scan(~r/System\.(?:get_env|fetch_env!?)\("([A-Z0-9_]+)"/, File.read!(&1))
      )
      |> Enum.map(fn [_, name] -> name end)

    assert read -- allowed == []
  end

  test "update appends missing variables with their comments and keeps the rest" do
    current = "A=secret\nX=mine"

    assert EnvFile.update(@example, current) ==
             "A=secret\nX=mine\n\n# The second secret,\n# over two lines.\nB=\nC=\n"
  end

  test "update leaves a complete file alone" do
    assert EnvFile.update(@example, "A=1\nB=2\nC=3\n") == "A=1\nB=2\nC=3\n"
  end

  test "replace starts over from the example, keeping existing values" do
    assert EnvFile.replace(@example, "B=two\nX=gone\n") ==
             String.replace(@example, "B=\n", "B=two\n")
  end

  @tag :tmp_dir
  test "write leaves the file at mode 600", %{tmp_dir: dir} do
    path = Path.join(dir, "cinema.env")
    File.write!(path, "A=1\n")
    File.chmod!(path, 0o644)

    assert :ok = EnvFile.write(path, "A=2\n")
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    assert File.read!(path) == "A=2\n"
  end
end
