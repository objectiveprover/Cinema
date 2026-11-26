defmodule Cinema.Listen do
  @moduledoc """
  Picks the port the server listens on.

  With `port` 0 in the config (never assigned), each port from 20000 up is
  tried by actually starting the listener on it, so two services starting
  at the same moment can't end up with the same one; the first that works
  is kept. A configured port is the only one ever used: if it's taken, the
  server stops with an error naming it.
  """

  @range 20_000..20_999

  def range, do: @range

  @doc """
  Calls `start.(port)` on the configured port, or on each port of `range`
  when `configured` is 0, until it succeeds. `start` returns `{:ok, term}`
  or `{:error, reason}`; reasons that mean "address in use" move on to the
  next port, anything else stops.
  """
  @spec bind(non_neg_integer(), (pos_integer() -> {:ok, term} | {:error, term}), Range.t()) ::
          {:ok, pos_integer(), term} | {:error, String.t()}
  def bind(configured, start, range \\ @range)

  def bind(0, start, first..last//_ = range) do
    Enum.reduce_while(range, {:error, "every port in #{first}–#{last} is taken"}, fn port, acc ->
      case start.(port) do
        {:ok, result} ->
          {:halt, {:ok, port, result}}

        {:error, reason} ->
          if in_use?(reason),
            do: {:cont, acc},
            else: {:halt, {:error, "can't listen on port #{port}: #{inspect(reason)}"}}
      end
    end)
  end

  def bind(port, start, _range) do
    case start.(port) do
      {:ok, result} ->
        {:ok, port, result}

      {:error, reason} ->
        if in_use?(reason),
          do: {:error, "port #{port} (set in the config) is already in use"},
          else: {:error, "can't listen on port #{port}: #{inspect(reason)}"}
    end
  end

  @doc "Whether an error (however deeply wrapped) is EADDRINUSE."
  def in_use?(:eaddrinuse), do: true
  def in_use?(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> Enum.any?(&in_use?/1)
  def in_use?(list) when is_list(list), do: Enum.any?(list, &in_use?/1)
  def in_use?(%{} = map) when not is_struct(map), do: map |> Map.values() |> Enum.any?(&in_use?/1)
  def in_use?(%{__exception__: true} = e), do: Exception.message(e) =~ "eaddrinuse"
  def in_use?(_), do: false
end
