defmodule Cinema.DataCase do
  @moduledoc "Tests that use the databases, each inside a sandbox transaction."
  use ExUnit.CaseTemplate

  using do
    quote do
      alias Cinema.{MetaRepo, Repo}
      import Ecto.Query
      import Cinema.DataCase
    end
  end

  setup tags do
    setup_sandbox(tags)
    :ok
  end

  def setup_sandbox(tags) do
    for repo <- [Cinema.Repo, Cinema.MetaRepo] do
      pid = Ecto.Adapters.SQL.Sandbox.start_owner!(repo, shared: not tags[:async])
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    end
  end
end
