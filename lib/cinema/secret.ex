defmodule Cinema.Secret do
  @moduledoc """
  The key that signs LiveView connections: `SECRET_KEY_BASE` from the
  environment, or one generated on first start and kept (mode 600) in
  `~/.local/share/cinema/secret_key_base`, so restarts don't drop sessions.
  """

  def key_base(dir \\ Cinema.Paths.data_dir()) do
    Cinema.Env.get(:secret_key_base) || stored(Path.join(dir, "secret_key_base"))
  end

  defp stored(path) do
    case File.read(path) do
      {:ok, key} when byte_size(key) >= 64 ->
        String.trim(key)

      _ ->
        key = :crypto.strong_rand_bytes(48) |> Base.encode64()
        File.mkdir_p!(Path.dirname(path))
        File.chmod!(Path.dirname(path), 0o700)
        :ok = Cinema.EnvFile.write(path, key)
        key
    end
  end
end
