defmodule Cinema.Stream.Session do
  @moduledoc """
  One playback of one file: the renditions being produced for it (the video
  and whichever audio tracks the player asks for), each by its own ffmpeg.

  ffmpeg writes fragmented MP4 to stdout; the session cuts the stream into
  the segments the plan announced (`Cinema.Stream.Plan`), keeping them as
  files in the cache directory until the player has moved past them.

  * **Pacing.** ffmpeg's output flows only as the session acknowledges it
    (MuonTrap's window). Once the video is `@ahead` segments ahead of what
    the player last asked for, the session stops acknowledging, so ffmpeg
    waits; it carries on when the player catches up. Audio is small and
    simply runs ahead.
  * **Seeking.** A request for a segment that isn't made and isn't about to
    be starts ffmpeg again at that segment.
  * **Idling.** A session nobody has asked anything of for a minute stops.
    The URLs name the file, so a player that comes back later just starts
    a new one.
  """
  use GenServer, restart: :temporary
  require Logger

  alias Cinema.Stream.{Encoder, MP4, Plan}

  @ahead 6
  @keep_behind 3
  @idle_ms 60_000
  # How much output ffmpeg may send before waiting for acknowledgement.
  @window 1_048_576

  def start_link({id, file}), do: GenServer.start_link(__MODULE__, {id, file}, name: via(id))
  def via(id), do: {:via, Registry, {Cinema.Stream.Registry, id}}

  # ---- Callbacks ---------------------------------------------------------------

  @impl true
  def init({id, file}) do
    Process.flag(:trap_exit, true)

    with {:ok, plan, source} <- Cinema.Stream.plan_for(file) do
      dir = Path.join([Cinema.Paths.cache_dir(), "hls", id])
      File.rm_rf!(dir)
      File.mkdir_p!(dir)
      Process.send_after(self(), :tick, 15_000)
      touch(id)

      {:ok,
       %{
         id: id,
         file_id: file.id,
         source: source,
         plan: plan,
         dir: dir,
         renditions: %{},
         ports: %{},
         last_active: now()
       }}
    else
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call(:plan, _from, state), do: {:reply, state.plan, active(state)}

  def handle_call({:init, key}, from, state) do
    state = active(state)

    with {:ok, r} <- rendition(state, key) do
      cond do
        r.init ->
          {:reply, {:ok, r.init}, put(state, r)}

        r.port ->
          {:noreply, put(state, %{r | init_waiters: [from | r.init_waiters]})}

        true ->
          r = start(state, r, max(r.last_request, 0))
          {:noreply, put(state, %{r | init_waiters: [from | r.init_waiters]})}
      end
      |> track_ports()
    else
      error -> {:reply, error, state}
    end
  end

  def handle_call({:segment, key, n}, from, state) do
    state = active(state)
    count = Plan.segment_count(state.plan)

    with {:ok, r} <- rendition(state, key),
         true <- n in 0..(count - 1)//1 || {:error, :not_found} do
      r = %{r | last_request: n}

      cond do
        MapSet.member?(r.done, n) ->
          r = r |> clean_behind(n) |> resume()
          {:reply, {:ok, segment_path(r, n)}, put(state, r)}

        r.run && r.port && n >= r.run.current && n <= r.run.current + 2 ->
          r = %{r | waiters: Map.update(r.waiters, n, [from], &[from | &1])} |> resume()
          {:noreply, put(state, r)}

        true ->
          r = r |> stop() |> then(&start(state, &1, n))
          r = %{r | waiters: Map.put(r.waiters, n, [from])}
          {:noreply, put(state, r)}
      end
      |> track_ports()
    else
      error -> {:reply, error, state}
    end
  end

  @impl true
  def handle_info({port, {:data, data}}, state) when is_map_key(state.ports, port) do
    key = state.ports[port]
    r = state.renditions[key]
    r = r |> receive_data(data, state) |> acknowledge(byte_size(data))
    {:noreply, put(state, r)}
  end

  def handle_info({port, {:exit_status, status}}, state) when is_map_key(state.ports, port) do
    key = state.ports[port]
    r = state.renditions[key]

    r =
      if status == 0 do
        r |> finish_segment(state)
      else
        Logger.warning(
          "ffmpeg stopped with status #{status} for #{inspect(key)} of file #{state.file_id}"
        )

        r
      end

    r =
      %{r | port: nil, run: nil}
      |> fail_waiters(:ffmpeg_failed)
      |> fail_init_waiters(:ffmpeg_failed)

    {:noreply, %{put(state, r) | ports: Map.delete(state.ports, port)}}
  end

  def handle_info({_port, _}, state), do: {:noreply, state}
  # MuonTrap's port can die with :epipe when an acknowledgement races
  # ffmpeg's exit; by then all its output has arrived. The segment it was
  # writing is complete if it's the last one; anything else still missing
  # is made by a new run on the next request.
  def handle_info({:EXIT, port, :epipe}, state) when is_map_key(state.ports, port) do
    key = state.ports[port]
    r = state.renditions[key]
    last = Plan.segment_count(state.plan) - 1
    r = if r.run && r.run.current == last, do: finish_segment(r, state), else: r

    r =
      %{r | port: nil, run: nil}
      |> fail_waiters(:ffmpeg_failed)
      |> fail_init_waiters(:ffmpeg_failed)

    {:noreply, %{put(state, r) | ports: Map.delete(state.ports, port)}}
  end

  def handle_info({:EXIT, _port, _reason}, state), do: {:noreply, state}

  def handle_info(:tick, state) do
    if now() - state.last_active > @idle_ms do
      {:stop, :normal, state}
    else
      Process.send_after(self(), :tick, 15_000)
      {:noreply, state}
    end
  end

  @impl true
  def terminate(_reason, state) do
    Enum.each(Map.keys(state.ports), &close/1)
    File.rm_rf(state.dir)
  end

  # ---- Renditions ----------------------------------------------------------------

  defp rendition(state, key) do
    case state.renditions[key] do
      nil -> new_rendition(state, key)
      r -> {:ok, r}
    end
  end

  defp new_rendition(%{plan: %{video: %{} = video}} = state, :video),
    do: {:ok, blank(state, :video, video)}

  defp new_rendition(%{plan: %{sdr: %{} = sdr}} = state, :sdr),
    do: {:ok, blank(state, :sdr, sdr)}

  defp new_rendition(state, {:audio, index}) do
    case Enum.find(state.plan.audio, &(&1.index == index)) do
      nil -> {:error, :not_found}
      track -> {:ok, blank(state, {:audio, index}, track)}
    end
  end

  defp new_rendition(_state, _key), do: {:error, :not_found}

  defp blank(state, key, stream) do
    dir = Path.join(state.dir, rendition_dir(key))
    File.mkdir_p!(dir)

    %{
      key: key,
      stream: stream,
      dir: dir,
      init: nil,
      timescale: nil,
      done: MapSet.new(),
      port: nil,
      run: nil,
      waiters: %{},
      init_waiters: [],
      last_request: -1,
      paused: false,
      unacked: 0
    }
  end

  defp rendition_dir(:video), do: "v"
  defp rendition_dir(:sdr), do: "sdr"
  defp rendition_dir({:audio, i}), do: "a#{i}"

  # The video and its SDR alternative are paced and cleaned up alike.
  defp video?(key), do: key in [:video, :sdr]

  defp put(state, r), do: %{state | renditions: Map.put(state.renditions, r.key, r)}

  defp track_ports({tag, reply, state}), do: {tag, reply, index_ports(state)}
  defp track_ports({tag, state}), do: {tag, index_ports(state)}

  defp index_ports(state) do
    ports = for {key, %{port: port}} <- state.renditions, port != nil, into: %{}, do: {port, key}
    %{state | ports: ports}
  end

  defp segment_path(r, n), do: Path.join(r.dir, "#{n}.m4s")

  # ---- Running ffmpeg ---------------------------------------------------------------

  defp start(state, r, n) do
    args = Cinema.Stream.ffmpeg_args(state.plan, r.key, r.stream, state.source, n, Encoder)

    ffmpeg =
      System.find_executable(Cinema.Settings.get(:ffmpeg_path)) ||
        Cinema.Settings.get(:ffmpeg_path)

    port =
      Port.open({:spawn_executable, MuonTrap.Port.muontrap_path()}, [
        :binary,
        :exit_status,
        args: ["--capture-output", "--stdio-window", "#{window()}", "--", ffmpeg | args]
      ])

    fail_waiters(
      %{
        r
        | port: port,
          paused: false,
          unacked: 0,
          run: %{start: n, current: n, buffer: "", header: [], moof: nil, frags: []}
      },
      :superseded
    )
  end

  defp window, do: Application.get_env(:cinema, :stream_window, @window)

  defp stop(%{port: nil} = r), do: r

  defp stop(r) do
    close(r.port)
    %{r | port: nil, run: nil, paused: false, unacked: 0}
  end

  defp close(port) do
    Port.close(port)
  rescue
    ArgumentError -> :ok
  end

  # MuonTrap forwards output only up to its window until it's acknowledged;
  # each ack byte is one less than the number of bytes it acknowledges.
  defp acknowledge(%{paused: true} = r, bytes), do: %{r | unacked: r.unacked + bytes}

  defp acknowledge(r, bytes) do
    command(r.port, ack(bytes))
    r
  end

  # ffmpeg's last output arrives just before its exit; by then the port
  # may be closed, and there's nothing left to acknowledge.
  defp command(port, data) do
    Port.command(port, data)
  rescue
    ArgumentError -> :ok
  end

  defp ack(bytes),
    do: [
      :binary.copy(<<255>>, div(bytes, 256)),
      if(rem(bytes, 256) > 0, do: <<rem(bytes, 256) - 1>>, else: <<>>)
    ]

  defp resume(%{paused: true, port: port, unacked: unacked} = r) when port != nil do
    if ahead(r) < @ahead do
      if unacked > 0, do: command(port, ack(unacked))
      %{r | paused: false, unacked: 0}
    else
      r
    end
  end

  defp resume(r), do: r

  defp ahead(%{run: %{current: current}, last_request: last}), do: current - last
  defp ahead(_), do: 0

  # ---- Cutting the stream into segments ------------------------------------------------

  defp receive_data(%{run: nil} = r, _data, _state), do: r

  defp receive_data(r, data, state) do
    {boxes, rest} = MP4.split(r.run.buffer <> data)
    r = put_in(r.run.buffer, rest)
    Enum.reduce(boxes, r, &take_box(&1, &2, state))
  end

  defp take_box({"ftyp", box}, r, _state), do: put_in(r.run.header, [box])

  defp take_box({"moov", box}, r, _state) do
    r = %{r | timescale: MP4.timescale(box)}

    if r.init do
      r
    else
      path = Path.join(r.dir, "init.mp4")
      File.write!(path, [r.run.header, box])
      Enum.each(r.init_waiters, &GenServer.reply(&1, {:ok, path}))
      %{r | init: path, init_waiters: []}
    end
  end

  defp take_box({"moof", box}, r, _state), do: put_in(r.run.moof, box)

  defp take_box({"mdat", box}, %{run: %{moof: moof}} = r, state) when moof != nil do
    time = MP4.decode_time(moof) / r.timescale - Plan.offset()
    tolerance = if video?(r.key), do: 0.5, else: 0.1
    segment = Plan.segment_at(state.plan, time, tolerance)
    r = put_in(r.run.moof, nil)

    cond do
      # Before the segment this run started for (it began a little early).
      segment < r.run.start ->
        r

      segment == r.run.current ->
        update_in(r.run.frags, &[{moof, box} | &1])

      true ->
        r = finish_segment(r, state)
        %{r | run: %{r.run | current: segment, frags: [{moof, box}]}}
    end
  end

  defp take_box(_other, r, _state), do: r

  defp finish_segment(%{run: %{frags: []}} = r, _state), do: r

  defp finish_segment(%{run: %{current: n, frags: frags}} = r, _state) do
    data =
      frags
      |> Enum.reverse()
      |> Enum.with_index(1)
      |> Enum.map(fn {{moof, mdat}, i} -> [MP4.put_sequence(moof, n * 1000 + i), mdat] end)

    File.write!(segment_path(r, n), data)
    {waiting, waiters} = Map.pop(r.waiters, n, [])
    Enum.each(waiting, &GenServer.reply(&1, {:ok, segment_path(r, n)}))

    r = %{r | done: MapSet.put(r.done, n), waiters: waiters, run: %{r.run | frags: []}}

    # Far enough ahead: let ffmpeg wait (it carries on in resume/1).
    if video?(r.key) and n - r.last_request >= @ahead, do: %{r | paused: true}, else: r
  end

  defp fail_waiters(r, reason) do
    Enum.each(r.waiters, fn {_n, froms} ->
      Enum.each(froms, &GenServer.reply(&1, {:error, reason}))
    end)

    %{r | waiters: %{}}
  end

  defp fail_init_waiters(r, reason) do
    Enum.each(r.init_waiters, &GenServer.reply(&1, {:error, reason}))
    %{r | init_waiters: []}
  end

  # Video segments the player is done with are deleted; audio is small.
  defp clean_behind(%{key: key} = r, n) when key in [:video, :sdr] do
    {old, keep} = Enum.split_with(r.done, &(&1 < n - @keep_behind))
    Enum.each(old, &File.rm(segment_path(r, &1)))
    %{r | done: MapSet.new(keep)}
  end

  defp clean_behind(r, _n), do: r

  # ---- Activity ----------------------------------------------------------------------

  defp active(state) do
    touch(state.id)
    %{state | last_active: now()}
  end

  # The registry keeps each session's last activity, to stop the least
  # recently used one when too many are open.
  defp touch(id), do: Registry.update_value(Cinema.Stream.Registry, id, fn _ -> now() end)

  defp now, do: System.monotonic_time(:millisecond)
end
