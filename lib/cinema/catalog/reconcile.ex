defmodule Cinema.Catalog.Reconcile do
  @moduledoc """
  Keeps the catalogue honest about the disk: a file that's gone (deleted by
  hand, or on a drive that isn't mounted) is marked missing, so its title
  disappears from the pages until it's back. Nothing is ever imported from
  the library folders; only Cinema puts files there.
  """
  import Ecto.Query
  alias Cinema.{Libraries, Repo}
  alias Cinema.Catalog.MediaFile

  @doc "Checks every file; returns how many changed state."
  def run do
    dirs = Map.new(Libraries.list(), &{&1.id, Libraries.dir(&1)})

    changed =
      Repo.all(from f in MediaFile, select: {f.id, f.library_id, f.path, f.missing})
      |> Enum.filter(fn {_, library_id, path, missing} ->
        File.exists?(Path.join(dirs[library_id], path)) == missing
      end)
      |> Enum.group_by(fn {_, _, _, missing} -> not missing end, fn {id, _, _, _} -> id end)

    Enum.each(changed, fn {missing, ids} ->
      Repo.update_all(from(f in MediaFile, where: f.id in ^ids), set: [missing: missing])
    end)

    count = changed |> Map.values() |> Enum.map(&length/1) |> Enum.sum()
    if count > 0, do: Phoenix.PubSub.broadcast(Cinema.PubSub, "library", :library_changed)
    count
  end
end
