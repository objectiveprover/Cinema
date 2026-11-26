defmodule Cinema.Cmd do
  @moduledoc """
  Runs a short external command (ffprobe, a quick ffmpeg) and collects its
  output, like `System.cmd/3` but with a timeout that kills the process.

  Long-running ffmpeg for playback goes through MuonTrap instead (see
  `Cinema.Stream.Session`), which needs its output flow control.
  """

  @doc "`{output, exit_status}` or `{output, :timeout}`."
  def run(command, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 60_000)

    case System.find_executable(command) do
      nil ->
        {"#{command} not found", :enoent}

      exe ->
        port_opts =
          [:binary, :exit_status, :hide, args: args] ++
            if(opts[:stderr_to_stdout], do: [:stderr_to_stdout], else: [])

        port = Port.open({:spawn_executable, exe}, port_opts)
        deadline = System.monotonic_time(:millisecond) + timeout
        collect(port, [], deadline)
    end
  end

  defp collect(port, acc, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, data}} -> collect(port, [acc | data], deadline)
      {^port, {:exit_status, status}} -> {IO.iodata_to_binary(acc), status}
    after
      remaining ->
        kill(port)
        {IO.iodata_to_binary(acc), :timeout}
    end
  end

  defp kill(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} ->
        System.cmd("kill", ["-KILL", Integer.to_string(pid)], stderr_to_stdout: true)

      nil ->
        :ok
    end

    Port.close(port)
  rescue
    ArgumentError -> :ok
  end
end
