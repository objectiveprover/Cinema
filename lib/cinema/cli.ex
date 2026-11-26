defmodule Cinema.CLI do
  @moduledoc """
  The `cinema` command line, run by the launcher in `~/.local/bin/cinema`
  without starting the application (only `serve` starts it, and the launcher
  handles that one itself).

  `run/1` is pure apart from reading and writing the files it is asked about:
  it returns the exit code and what to print, and `main/1` does the printing.
  """

  alias Cinema.{Config, EnvFile}

  @usage """
  usage: cinema <command>

    serve                      run the server
    config version             show the config's version and the current one
    config update              add missing settings and raise the version
    config path                print where the config file is
    config template            print the default config
    serviceman-info            describe this service for ServiceMan (JSON)
    caddyman-info              the same, for CaddyMan
  """

  @doc "Entry point for `bin/cinema eval`; halts with the command's exit code."
  def main(argv \\ System.argv()) do
    {code, out, err} = run(argv)
    if out != "", do: IO.write(out)
    if err != "", do: IO.write(:stderr, err)
    System.halt(code)
  end

  @type result :: {non_neg_integer(), iodata(), iodata()}

  @spec run([String.t()]) :: result
  def run(["config", "version"]), do: config_version(Config.path())
  def run(["config", "version", path]), do: config_version(path)
  def run(["config", "update"]), do: config_update(Config.path())
  def run(["config", "update", path]), do: config_update(path)
  def run(["config", "path"]), do: ok(Config.path() <> "\n")
  def run(["config", "template"]), do: ok(Config.template())
  def run(["config", "carry-port", from, to]), do: carry_port(from, to)
  def run([cmd]) when cmd in ["serviceman-info", "caddyman-info"], do: ok(service_info() <> "\n")
  def run(["env-file", action, example, file]), do: env_file(action, example, file)
  def run(["serve"]), do: fail("start the server with the launcher: cinema serve\n")
  def run(args) when args in [[], ["help"], ["--help"], ["-h"]], do: ok(@usage)
  def run(_), do: {2, "", @usage}

  defp ok(out), do: {0, out, ""}
  defp fail(err), do: {1, "", err}

  defp config_version(path) do
    current = Config.current_version()

    case Config.read(path) do
      {:ok, %{"version" => v}} when is_integer(v) and v >= current ->
        ok("#{Config.display_path(path)}: version #{v} (current: #{current})\n")

      {:ok, %{"version" => v}} when is_integer(v) ->
        ok(
          "#{Config.display_path(path)}: version #{v}, current is #{current}: out of date " <>
            "(`cinema config update` adds the new settings)\n"
        )

      {:ok, _} ->
        fail("#{Config.display_path(path)} has no valid \"version\"\n")

      {:error, reason} ->
        if File.exists?(path),
          do: fail(reason <> "\n"),
          else:
            ok(
              "#{Config.display_path(path)} does not exist (`cinema config update` creates it)\n"
            )
    end
  end

  defp config_update(path) do
    shown = Config.display_path(path)

    case Config.update(path) do
      {:created, v} ->
        ok("created #{shown} (version #{v})\n")

      {:unchanged, v} ->
        ok("#{shown} is up to date (version #{v})\n")

      {:updated, from, to, []} ->
        ok("updated #{shown} from version #{from} to #{to}\n")

      {:updated, from, to, added} ->
        ok("updated #{shown} from version #{from} to #{to}; added #{Enum.join(added, ", ")}\n")

      {:error, reason} ->
        fail(reason <> "\n")
    end
  end

  defp carry_port(from, to) do
    case Config.carry_port(from, to) do
      :ok -> ok("")
      {:error, reason} -> fail(reason <> "\n")
    end
  end

  @doc """
  The JSON ServiceMan and CaddyMan read to fill in their forms. Needs no
  network and works before the first start (`port` is null until then).
  """
  def service_info(config_path \\ Config.path()) do
    port =
      case Config.read(config_path) do
        {:ok, %{"port" => port}} when is_integer(port) and port > 0 -> port
        _ -> nil
      end

    encode_ordered([
      {"serviceman_info", 1},
      {"caddyman_info", 1},
      {"name", "cinema"},
      {"description", "Media server for movies and TV shows"},
      {"args", ["serve"]},
      {"port", port},
      {"health_path", "/healthz"},
      {"config_path", Config.display_path(config_path)},
      {"env_file", "~/.secrets/cinema.env"},
      {"proxy", [{"https", true}, {"trusted_only", true}, {"redirect_root", ""}]}
    ])
  end

  # Objects as lists of pairs keep the documented field order.
  defp encode_ordered([{_, _} | _] = pairs),
    do:
      "{" <>
        Enum.map_join(pairs, ",", fn {k, v} -> JSON.encode!(k) <> ":" <> encode_ordered(v) end) <>
        "}"

  defp encode_ordered(other), do: JSON.encode!(other)

  defp env_file("status", example, file) do
    with {:ok, example_text} <- File.read(example) do
      case File.read(file) do
        {:ok, text} ->
          case EnvFile.missing(example_text, text) do
            [] -> ok("#{file} has every variable in #{Path.basename(example)}\n")
            names -> ok("#{file} is missing: #{Enum.join(names, ", ")}\n")
          end

        {:error, :enoent} ->
          ok("#{file} does not exist\n")

        {:error, reason} ->
          fail("can't read #{file}: #{:file.format_error(reason)}\n")
      end
    else
      {:error, reason} -> fail("can't read #{example}: #{:file.format_error(reason)}\n")
    end
  end

  defp env_file(action, example, file) when action in ["update", "replace"] do
    with {:ok, example_text} <- File.read(example),
         {:ok, text} <- File.read(file),
         new_text = apply(EnvFile, String.to_existing_atom(action), [example_text, text]),
         :ok <- EnvFile.write(file, new_text) do
      case EnvFile.missing(example_text, text) do
        [] when action == "update" -> ok("#{file} already has every variable\n")
        [] -> ok("replaced #{file}, keeping existing values\n")
        names -> ok("#{action}d #{file}; added #{Enum.join(names, ", ")} (empty)\n")
      end
    else
      {:error, reason} -> fail("env file: #{:file.format_error(reason)}\n")
    end
  end

  defp env_file(_, _, _),
    do: {2, "", "usage: cinema env-file status|update|replace EXAMPLE FILE\n"}
end
