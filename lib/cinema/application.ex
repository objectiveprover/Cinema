defmodule Cinema.Application do
  @moduledoc false
  use Application
  require Logger

  alias Cinema.{Config, Listen, Paths}

  @impl true
  def start(_type, _args) do
    with {:ok, config, config_path} <- load_config(),
         :ok <- prepare_media_dir(config.media_dir) do
      Paths.put_media_dir(config.media_dir)
      configure_endpoint()

      {:ok, sup} =
        Supervisor.start_link(children(), strategy: :one_for_one, name: Cinema.Supervisor)

      boot(sup)

      case start_endpoint(sup, config, config_path) do
        :ok -> {:ok, sup}
        {:error, message} -> stop(sup, message)
      end
    else
      {:error, message} -> fail(message)
    end
  end

  defp children do
    [
      Cinema.Repo,
      Cinema.MetaRepo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:cinema, :ecto_repos), skip: migrations_skipped?()},
      {Phoenix.PubSub, name: Cinema.PubSub}
    ] ++
      Cinema.Stream.child_specs() ++
      [
        {Oban, Application.fetch_env!(:cinema, Oban)}
      ]
  end

  # Once the databases are migrated: settings into the cache, the default
  # libraries and every library's folders, then the inbox scanner.
  defp boot(sup) do
    if Application.get_env(:cinema, :boot, true) do
      Cinema.Settings.load()
      Cinema.Libraries.ensure_defaults()
      {:ok, _} = Supervisor.start_child(sup, Cinema.Import.Scanner)
    end
  end

  # Tests migrate through `mix test`'s alias, against their own sandboxed files.
  defp migrations_skipped?, do: Application.get_env(:cinema, :config_file) == :none

  # Tests run without a config file and use the Media root from config/test.exs.
  defp load_config do
    case Application.get_env(:cinema, :config_file) do
      :none ->
        {:ok, %{Config.default() | media_dir: Application.fetch_env!(:cinema, :media_dir)}, nil}

      _ ->
        path = Config.path()

        if File.exists?(path) do
          with {:ok, config} <- Config.load(path) do
            warn_if_outdated(config, path)
            {:ok, config, path}
          end
          |> case do
            {:error, reason} when is_binary(reason) ->
              {:error, "#{Config.display_path(path)}: #{reason}"}

            ok ->
              ok
          end
        else
          {:error,
           "no config at #{Config.display_path(path)}: run `make install`, " <>
             "or `cinema config update` to create it from the template"}
        end
    end
  end

  defp warn_if_outdated(%{version: version}, path) do
    current = Config.current_version()

    if version < current do
      Logger.warning(
        "#{Config.display_path(path)} is at version #{version}; the current version is #{current}. " <>
          "Run `cinema config update` to add the new settings."
      )
    end
  end

  defp prepare_media_dir(dir) do
    with :ok <- File.mkdir_p(dir),
         :ok <- File.mkdir_p(Path.join(dir, "metadata")),
         :ok <- create_database(Path.join(dir, "cinema.db")),
         :ok <- create_database(Path.join([dir, "metadata", "metadata.db"])) do
      :ok
    else
      {:error, reason} when is_binary(reason) ->
        {:error, reason}

      {:error, reason} ->
        {:error, "can't create the Media directory #{dir}: #{:file.format_error(reason)}"}
    end
  end

  # A new database is created (and switched to WAL) through one connection
  # before the pool opens several at once, which would race for the lock.
  defp create_database(path) do
    if File.exists?(path) or Application.get_env(:cinema, :config_file) == :none do
      :ok
    else
      with {:ok, db} <- Exqlite.Sqlite3.open(path),
           :ok <- Exqlite.Sqlite3.execute(db, "PRAGMA journal_mode = WAL"),
           :ok <- Exqlite.Sqlite3.close(db) do
        :ok
      else
        {:error, reason} -> {:error, "can't create #{path}: #{inspect(reason)}"}
      end
    end
  end

  defp configure_endpoint do
    env = Application.get_env(:cinema, CinemaWeb.Endpoint, [])

    unless env[:secret_key_base] do
      Application.put_env(
        :cinema,
        CinemaWeb.Endpoint,
        Keyword.put(env, :secret_key_base, Cinema.Secret.key_base())
      )
    end
  end

  # Without a server (tests, scripts) the endpoint starts like any child.
  # With one, the listener is how the port gets picked (see Cinema.Listen).
  defp start_endpoint(sup, config, config_path) do
    if Phoenix.Endpoint.server?(:cinema, CinemaWeb.Endpoint) do
      case quiet_port_scan(config.port, fn ->
             Listen.bind(config.port, &start_endpoint_on(sup, &1))
           end) do
        {:ok, port, _pid} ->
          if config.port == 0, do: save_port(config_path, port)
          Logger.info("Cinema is listening on http://127.0.0.1:#{port}")
          :ok

        {:error, message} ->
          {:error, message}
      end
    else
      {:ok, _} = Supervisor.start_child(sup, CinemaWeb.Endpoint)
      :ok
    end
  end

  # While looking for a free port, a taken one is expected, not an error:
  # drop the listener's "already in use" reports for the length of the scan.
  defp quiet_port_scan(0, scan) do
    filter = fn %{msg: msg} = event, _ ->
      if inspect(msg) =~ "already in use", do: :stop, else: event
    end

    :logger.add_primary_filter(:cinema_port_scan, {filter, nil})

    try do
      scan.()
    after
      :logger.remove_primary_filter(:cinema_port_scan)
    end
  end

  defp quiet_port_scan(_configured, scan), do: scan.()

  defp start_endpoint_on(sup, port) do
    env = Application.get_env(:cinema, CinemaWeb.Endpoint, [])

    Application.put_env(
      :cinema,
      CinemaWeb.Endpoint,
      Keyword.put(env, :http, ip: {127, 0, 0, 1}, port: port)
    )

    Supervisor.start_child(sup, CinemaWeb.Endpoint)
  end

  defp save_port(nil, _port), do: :ok

  defp save_port(path, port) do
    case Config.put_port(path, port) do
      :ok ->
        Logger.info("Assigned port #{port}; saved in #{Config.display_path(path)}")

      {:error, reason} ->
        Logger.error("Assigned port #{port}, but couldn't save it: #{reason}")
    end
  end

  defp stop(sup, message) do
    Supervisor.stop(sup)
    fail(message)
  end

  # A server that can't start says why and exits 1, rather than crashing the
  # VM (which would print a boot trace and write erl_crash.dump).
  defp fail(message) do
    Logger.error(message)

    if Phoenix.Endpoint.server?(:cinema, CinemaWeb.Endpoint) do
      :logger_std_h.filesync(:default)
      System.halt(1)
    end

    {:error, message}
  end

  @impl true
  def config_change(changed, _new, removed) do
    CinemaWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
