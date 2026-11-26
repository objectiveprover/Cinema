defmodule Cinema.Import.Scanner do
  @moduledoc """
  Notices releases in the inboxes and queues each one once it has stopped
  changing.

  inotify (through `file_system`) says when something in an inbox changes;
  a full look also happens at startup, every `rescan_minutes`, and on
  "Scan now". A release is queued when its files (names, sizes, times) have
  stayed the same for `stability_seconds`, and never while a download is
  visibly still writing (`.part` files and the like).
  """
  use GenServer
  require Logger

  alias Cinema.{Import, Libraries, Paths, Settings}
  alias Cinema.Import.Release

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Looks at the inboxes now."
  def check, do: send(__MODULE__, :check)

  @impl true
  def init(_opts) do
    Phoenix.PubSub.subscribe(Cinema.PubSub, "libraries")
    send(self(), :rescan)
    {:ok, %{pending: %{}, watcher: start_watcher(), check: nil}}
  end

  defp start_watcher do
    case FileSystem.start_link(dirs: [Paths.inbox_root()]) do
      {:ok, pid} ->
        FileSystem.subscribe(pid)
        pid

      other ->
        Logger.warning(
          "can't watch the inboxes (#{inspect(other)}; is inotify-tools installed?): " <>
            "new files are noticed by the periodic rescan only"
        )

        nil
    end
  end

  @impl true
  def handle_info(:rescan, state) do
    Process.send_after(self(), :rescan, :timer.minutes(Settings.get(:rescan_minutes)))
    Cinema.Catalog.Reconcile.run()
    {:noreply, look(state)}
  end

  def handle_info(:check, state), do: {:noreply, look(%{state | check: nil})}

  def handle_info({:file_event, _pid, {path, _events}}, state) do
    if String.starts_with?(path, Paths.trash_dir()),
      do: {:noreply, state},
      else: {:noreply, soon(state, 1_000)}
  end

  def handle_info({:file_event, _pid, :stop}, state) do
    Logger.warning("the inbox watcher stopped; new files are noticed by the periodic rescan only")
    {:noreply, %{state | watcher: nil}}
  end

  def handle_info(:libraries_changed, state), do: {:noreply, soon(state, 1_000)}

  defp soon(%{check: nil} = state, ms),
    do: %{state | check: Process.send_after(self(), :check, ms)}

  defp soon(state, _ms), do: state

  defp look(state) do
    now = System.monotonic_time(:second)
    stability = Settings.get(:stability_seconds)

    releases =
      for library <- Libraries.list(),
          name <- list(Libraries.inbox(library)),
          do: {library, name}

    pending =
      Enum.reduce(releases, %{}, fn {library, name}, pending ->
        key = {library.id, name}
        inbox = Libraries.inbox(library)
        files = Release.files(Path.join(inbox, name), inbox)
        fingerprint = Release.fingerprint(files)

        cond do
          files == [] ->
            pending

          Release.in_progress?(files) ->
            Map.put(pending, key, {fingerprint, now})

          Import.known?(library, name, fingerprint) ->
            pending

          match?({^fingerprint, since} when now - since >= stability, state.pending[key]) ->
            Import.enqueue_release(library, name, fingerprint)
            pending

          match?({^fingerprint, _}, state.pending[key]) ->
            Map.put(pending, key, state.pending[key])

          true ->
            Map.put(pending, key, {fingerprint, now})
        end
      end)

    Import.forget_missing(MapSet.new(releases, fn {library, name} -> {library.id, name} end))

    state = %{state | pending: pending}
    if pending == %{}, do: state, else: soon(state, :timer.seconds(max(div(stability, 3), 2)))
  end

  defp list(inbox) do
    case File.ls(inbox) do
      {:ok, names} -> names |> Enum.reject(&String.starts_with?(&1, ".")) |> Enum.sort()
      {:error, _} -> []
    end
  end
end
