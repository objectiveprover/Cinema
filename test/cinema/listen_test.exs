defmodule Cinema.ListenTest do
  use ExUnit.Case, async: true

  alias Cinema.Listen

  # Ports for these tests come from a range well away from the real one.
  defp free_range(size) do
    {:ok, socket} = :gen_tcp.listen(0, [])
    {:ok, port} = :inet.port(socket)
    :gen_tcp.close(socket)
    port..(port + size - 1)
  end

  defp listen(port), do: :gen_tcp.listen(port, [:binary, ip: {127, 0, 0, 1}, active: false])

  test "takes the first port in the range that binds" do
    first.._//_ = range = free_range(3)
    {:ok, blocker} = listen(first)

    assert {:ok, port, socket} = Listen.bind(0, &listen/1, range)
    assert port == first + 1

    :gen_tcp.close(socket)
    :gen_tcp.close(blocker)
  end

  test "fails clearly when every port in the range is taken" do
    first..last//_ = range = free_range(2)
    blockers = for port <- range, do: elem(listen(port), 1)

    assert {:error, message} = Listen.bind(0, &listen/1, range)
    assert message == "every port in #{first}–#{last} is taken"

    Enum.each(blockers, &:gen_tcp.close/1)
  end

  test "a configured port that is taken is an error naming it, never another port" do
    first.._//_ = free_range(1)
    {:ok, blocker} = listen(first)

    assert {:error, message} = Listen.bind(first, &listen/1)
    assert message =~ "port #{first}"
    assert message =~ "already in use"

    :gen_tcp.close(blocker)
  end

  test "two services starting at the same moment get different ports" do
    range = free_range(10)
    test = self()

    # Each "service" keeps its listener open until both have started.
    start = fn ->
      spawn_link(fn ->
        {:ok, port, _socket} = Listen.bind(0, &listen/1, range)
        send(test, {:bound, port})
        receive do: (:stop -> :ok)
      end)
    end

    services = [start.(), start.()]
    assert_receive {:bound, a}, 1000
    assert_receive {:bound, b}, 1000
    assert a != b
    Enum.each(services, &send(&1, :stop))
  end

  test "recognises Bandit's address-in-use failure" do
    first.._//_ = range = free_range(2)
    {:ok, blocker} = listen(first)

    start = fn port ->
      Bandit.start_link(
        plug: CinemaWeb.Health,
        ip: {127, 0, 0, 1},
        port: port,
        startup_log: false
      )
    end

    Process.flag(:trap_exit, true)
    assert {:ok, port, pid} = Listen.bind(0, start, range)
    assert port == first + 1

    Supervisor.stop(pid)
    :gen_tcp.close(blocker)
  end
end
