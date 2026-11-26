defmodule Cinema.Libraries do
  @moduledoc """
  Libraries: each has a directory `<Media>/<Name>` that only Cinema writes
  to, and an inbox `<Media>/Inbox/<Name>` where new files are dropped.

  A library's `kind` decides how its files are matched and organized (see
  `Cinema.Import`); Movies and TV Shows exist from the first start.
  """
  import Ecto.Query
  alias Cinema.{Paths, Repo}
  alias Cinema.Libraries.Library

  @defaults [%{name: "Movies", kind: "movies"}, %{name: "TV Shows", kind: "shows"}]

  @doc "Libraries in their Home order."
  def list, do: Repo.all(from l in Library, order_by: [l.position, l.id])

  def get!(id), do: Repo.get!(Library, id)
  def get_by_slug(slug), do: Repo.get_by(Library, slug: slug)

  def dir(%Library{dir_name: name}), do: Path.join(Paths.media_dir(), name)
  def inbox(%Library{dir_name: name}), do: Path.join(Paths.inbox_root(), name)

  @doc "Creates the default libraries on the first start, and every library's directories."
  def ensure_defaults do
    if Repo.aggregate(Library, :count) == 0, do: Enum.each(@defaults, &create/1)
    Enum.each(list(), &make_dirs/1)
    File.mkdir_p!(Paths.trash_dir())
  end

  def change(library \\ %Library{}, attrs \\ %{}), do: Library.changeset(library, attrs)

  def create(attrs) do
    position = (Repo.one(from l in Library, select: max(l.position)) || -1) + 1

    with {:ok, library} <-
           %Library{position: position} |> Library.changeset(attrs) |> Repo.insert(),
         :ok <- make_dirs(library) do
      broadcast()
      {:ok, library}
    end
  end

  defp make_dirs(library) do
    with :ok <- File.mkdir_p(dir(library)), :ok <- File.mkdir_p(inbox(library)), do: :ok
  end

  @doc """
  Renames a library and its two directories. Stored paths are relative to
  the library's directory, so nothing else changes.
  """
  def rename(%Library{} = library, name) do
    changeset = Library.changeset(library, %{name: name})

    with {:ok, updated} <- Ecto.Changeset.apply_action(changeset, :update),
         :ok <- rename_dir(dir(library), dir(updated)),
         :ok <- rename_dir(inbox(library), inbox(updated)) do
      case Repo.update(changeset) do
        {:ok, saved} ->
          broadcast()
          {:ok, saved}

        error ->
          rename_dir(dir(updated), dir(library))
          rename_dir(inbox(updated), inbox(library))
          error
      end
    end
  end

  defp rename_dir(from, from), do: :ok

  defp rename_dir(from, to) do
    cond do
      File.exists?(to) and String.downcase(from) != String.downcase(to) ->
        {:error, "#{Path.basename(to)} already exists in the Media directory"}

      File.exists?(from) ->
        File.rename(from, to)

      true ->
        File.mkdir_p(to)
    end
  end

  @doc "Moves a library one place up or down in the Home order."
  def move(%Library{id: id}, direction) when direction in [:up, :down] do
    ids = Enum.map(list(), & &1.id)
    index = Enum.find_index(ids, &(&1 == id))
    target = if direction == :up, do: index - 1, else: index + 1

    if target in 0..(length(ids) - 1)//1 do
      ids
      |> List.replace_at(index, Enum.at(ids, target))
      |> List.replace_at(target, id)
      |> reorder()
    else
      :ok
    end
  end

  def reorder(ids) do
    Repo.transaction(fn ->
      ids
      |> Enum.with_index()
      |> Enum.each(fn {id, i} ->
        Repo.update_all(from(l in Library, where: l.id == ^id), set: [position: i])
      end)
    end)

    broadcast()
  end

  @doc "Removes a library from Cinema. Its directories and files stay on disk."
  def remove(%Library{} = library) do
    with {:ok, _} <- Repo.delete(library) do
      broadcast()
      :ok
    end
  end

  defp broadcast, do: Phoenix.PubSub.broadcast(Cinema.PubSub, "libraries", :libraries_changed)
end
