defmodule Cinema.Config do
  @moduledoc """
  The service config file, `~/.config/cinema/config.json`.

  It holds only what the service needs before it can open its database:
  where the Media root is and which port to listen on. Everything else is a
  setting stored in the database (see `Cinema.Settings`).

  The file is edited as text, never re-encoded, so formatting and key order
  stay as the user left them. Every edit is checked by parsing the result and
  comparing it with the intended value.
  """

  @template_file Path.expand("../../config.template.json", __DIR__)
  @external_resource @template_file
  @template File.read!(@template_file)
  @template_map JSON.decode!(@template)
  @current_version Map.fetch!(@template_map, "version")

  @type t :: %{version: pos_integer(), media_dir: String.t(), port: non_neg_integer()}

  @doc "The default config, as shipped in `config.template.json`."
  def template, do: @template

  @doc "The config version this program expects."
  def current_version, do: @current_version

  @doc """
  Where the config file is: `$CINEMA_CONFIG` when set (for development),
  otherwise `config.json` in `$XDG_CONFIG_HOME/cinema` (default `~/.config/cinema`).
  """
  def path do
    case System.get_env("CINEMA_CONFIG") do
      blank when blank in [nil, ""] -> Path.join([config_home(), "cinema", "config.json"])
      path -> Path.expand(path)
    end
  end

  defp config_home do
    case System.get_env("XDG_CONFIG_HOME") do
      blank when blank in [nil, ""] -> Path.join(System.user_home!(), ".config")
      dir -> dir
    end
  end

  @doc "`path/0` written with `~` for the home directory, for display."
  def display_path(path \\ path()), do: tildify(path)

  defp tildify(path) do
    home = System.user_home!()

    cond do
      path == home -> "~"
      String.starts_with?(path, home <> "/") -> "~" <> String.replace_prefix(path, home, "")
      true -> path
    end
  end

  @doc """
  Reads and validates the config at `path`. Settings missing from the file
  take the template's value.
  """
  @spec load(Path.t()) :: {:ok, t()} | {:error, String.t()}
  def load(path) do
    with {:ok, map} <- read(path) do
      from_map(Map.merge(@template_map, map))
    end
  end

  @doc "The config built from the template alone."
  def default do
    {:ok, config} = from_map(@template_map)
    config
  end

  @doc "Parses the file at `path` into a map."
  def read(path) do
    with {:ok, text} <- read_text(path), do: parse(text)
  end

  defp read_text(path) do
    case File.read(path) do
      {:ok, text} -> {:ok, text}
      {:error, :enoent} -> {:error, "#{tildify(path)} does not exist"}
      {:error, reason} -> {:error, "can't read #{tildify(path)}: #{:file.format_error(reason)}"}
    end
  end

  defp parse(text) do
    case JSON.decode(text) do
      {:ok, map} when is_map(map) -> {:ok, map}
      {:ok, _} -> {:error, "the config must be a JSON object"}
      {:error, error} -> {:error, "the config is not valid JSON (#{inspect(error)})"}
    end
  end

  defp from_map(%{"version" => version, "media_dir" => media_dir, "port" => port}) do
    cond do
      not (is_integer(version) and version >= 1) ->
        {:error, "\"version\" must be a whole number of at least 1"}

      not (is_binary(media_dir) and String.trim(media_dir) != "") ->
        {:error, "\"media_dir\" must be the path of the Media directory"}

      not (is_integer(port) and port in 0..65_535) ->
        {:error, "\"port\" must be 0 (not assigned yet) or a port number"}

      true ->
        {:ok, %{version: version, media_dir: expand(media_dir), port: port}}
    end
  end

  @doc "Expands `~` and resolves relative paths against the home directory."
  def expand(path) do
    home = System.user_home!()

    case path do
      "~" -> home
      "~/" <> rest -> Path.join(home, rest)
      _ -> Path.expand(path, home)
    end
  end

  @doc """
  Brings the config file up to the current version: adds the template's
  missing settings and raises `version`. Existing settings are never changed
  or removed. Creates the file from the template when there is none.
  """
  @spec update(Path.t()) ::
          {:created, pos_integer()}
          | {:unchanged, integer()}
          | {:updated, integer(), pos_integer(), [String.t()]}
          | {:error, String.t()}
  def update(path) do
    case File.read(path) do
      {:error, :enoent} ->
        with :ok <- write_atomic(path, @template), do: {:created, @current_version}

      {:ok, text} ->
        with {:ok, map} <- parse(text) do
          update_text(text, map) |> finish_update(path, map)
        end

      {:error, reason} ->
        {:error, "can't read #{tildify(path)}: #{:file.format_error(reason)}"}
    end
  end

  defp finish_update({:unchanged, _}, _path, map), do: {:unchanged, map["version"]}

  defp finish_update({:ok, text, added}, path, map) do
    with :ok <- write_atomic(path, text),
         do: {:updated, map["version"], @current_version, added}
  end

  defp finish_update({:error, :unverified}, path, _map),
    do: {:error, "can't update #{tildify(path)} automatically; edit it by hand"}

  @doc """
  The text of an updated config (pure): `{:ok, text, added_keys}`,
  `{:unchanged, text}` or `{:error, reason}`.
  """
  def update_text(text, map) do
    missing = @template_map |> Map.keys() |> Enum.reject(&Map.has_key?(map, &1)) |> Enum.sort()
    version = Map.get(map, "version")

    if missing == [] and is_integer(version) and version >= @current_version do
      {:unchanged, text}
    else
      new_version = max(if(is_integer(version), do: version, else: 0), @current_version)

      expected =
        map |> Map.merge(Map.take(@template_map, missing)) |> Map.put("version", new_version)

      edited =
        Enum.reduce(missing -- ["version"], put_value(text, "version", new_version), fn key,
                                                                                        acc ->
          put_value(acc, key, @template_map[key])
        end)

      case parse(edited) do
        {:ok, ^expected} -> {:ok, edited, missing -- ["version"]}
        _ -> {:error, :unverified}
      end
    end
  end

  @doc """
  Sets `port` in the config file at `path`, changing nothing else in it.
  """
  def put_port(path, port) when is_integer(port) do
    with {:ok, text} <- read_text(path),
         {:ok, map} <- parse(text),
         {:ok, edited} <- put_port_text(text, map, port) do
      write_atomic(path, edited)
    end
  end

  @doc "The config text with `port` set (pure)."
  def put_port_text(text, map, port) do
    edited = put_value(text, "port", port)
    expected = Map.put(map, "port", port)

    case parse(edited) do
      {:ok, ^expected} -> {:ok, edited}
      _ -> {:error, "can't write the port into the config; set \"port\": #{port} by hand"}
    end
  end

  @doc """
  Copies `port` from the config at `from` into the config at `to`
  (used by `make install` when replacing the config with the template).
  """
  def carry_port(from, to) do
    with {:ok, old} <- read(from),
         port when is_integer(port) and port > 0 <- Map.get(old, "port", 0) do
      put_port(to, port)
    else
      {:error, _} = error -> error
      _no_port -> :ok
    end
  end

  # Replaces the scalar value of a top-level `key`, or inserts the key before
  # the object's closing brace. Callers verify the result by parsing it.
  defp put_value(text, key, value) do
    encoded = JSON.encode!(value)

    pattern =
      ~r/("#{Regex.escape(key)}"\s*:\s*)(-?\d+(?:\.\d+)?|null|true|false|"(?:[^"\\]|\\.)*")/

    if Regex.match?(pattern, text) do
      Regex.replace(pattern, text, fn _, prefix, _ -> prefix <> encoded end, global: false)
    else
      insert_key(text, key, encoded)
    end
  end

  defp insert_key(text, key, encoded) do
    {head, tail} = split_at_last_brace(text)
    trimmed = String.trim_trailing(head)
    comma = if String.ends_with?(trimmed, "{"), do: "", else: ","

    trimmed <>
      comma <> "\n" <> indent(text) <> JSON.encode!(key) <> ": " <> encoded <> "\n" <> tail
  end

  defp split_at_last_brace(text) do
    case :binary.matches(text, "}") do
      [] ->
        {text, ""}

      matches ->
        {pos, _} = List.last(matches)
        {binary_part(text, 0, pos), binary_part(text, pos, byte_size(text) - pos)}
    end
  end

  defp indent(text) do
    case Regex.run(~r/\n([ \t]+)"/, text) do
      [_, indent] -> indent
      nil -> "  "
    end
  end

  @doc "Writes `contents` to `path` atomically, keeping the file's mode if it exists."
  def write_atomic(path, contents, default_mode \\ 0o644) do
    tmp = path <> ".tmp"

    mode =
      case File.stat(path) do
        {:ok, %File.Stat{mode: mode}} -> Bitwise.band(mode, 0o7777)
        _ -> default_mode
      end

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(tmp, contents),
         :ok <- File.chmod(tmp, mode),
         :ok <- File.rename(tmp, path) do
      :ok
    else
      {:error, reason} -> {:error, "can't write #{tildify(path)}: #{:file.format_error(reason)}"}
    end
  end
end
