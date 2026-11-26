defmodule Cinema.Trash do
  @moduledoc """
  `Inbox/.trash`: everything Cinema removes goes here instead of being
  deleted. Each entry is a folder `<date> <time> <Library>` holding the
  files as they were laid out (in the library or in its inbox).

  An entry can be moved back into its library's inbox, which imports it
  again (a title removed by mistake comes back with its `{tmdb-N}` tag), or
  deleted. Entries older than `trash_days` are deleted every hour.
  """
  alias Cinema.{Libraries, Paths, Settings}

  @stamp ~r/^(\d{4})-(\d{2})-(\d{2}) (\d{2})(\d{2})(\d{2}) (.+)$/

  @doc "The entries, newest first: name, library, when, size and file count."
  def list do
    case File.ls(Paths.trash_dir()) do
      {:ok, names} ->
        names
        |> Enum.reject(&String.starts_with?(&1, "."))
        |> Enum.map(&entry/1)
        |> Enum.sort_by(&DateTime.to_unix(&1.trashed_at), :desc)

      {:error, _} ->
        []
    end
  end

  defp entry(name) do
    path = Path.join(Paths.trash_dir(), name)

    files =
      Path.wildcard(Path.join(path, "**/*"), match_dot: true) |> Enum.filter(&File.regular?/1)

    {trashed_at, library} = parse(name, path)

    %{
      name: name,
      library: library,
      trashed_at: trashed_at,
      files: Enum.map(files, &Path.relative_to(&1, path)) |> Enum.sort(),
      size: files |> Enum.map(&File.stat!(&1).size) |> Enum.sum()
    }
  end

  defp parse(name, path) do
    case Regex.run(@stamp, name) do
      [_, y, mo, d, h, mi, s, library] ->
        {:ok, date} = Date.new(String.to_integer(y), String.to_integer(mo), String.to_integer(d))
        {:ok, time} = Time.new(String.to_integer(h), String.to_integer(mi), String.to_integer(s))
        {DateTime.new!(date, time), library}

      nil ->
        {File.stat!(path, time: :posix).mtime |> DateTime.from_unix!(), nil}
    end
  end

  defp path(name) do
    if name in ["", ".", ".."] or String.contains?(name, "/"),
      do: {:error, "No such entry."},
      else: {:ok, Path.join(Paths.trash_dir(), name)}
  end

  @doc """
  Moves an entry's contents back into its library's inbox, where they're
  imported again.
  """
  def restore(name) do
    with {:ok, path} <- path(name),
         %{library: label} when is_binary(label) <- entry(name),
         %{} = library <-
           Enum.find(Libraries.list(), &(&1.name == label)) ||
             {:error, "There's no library called #{label} any more."} do
      inbox = Libraries.inbox(library)

      result =
        path
        |> File.ls!()
        |> Enum.reduce_while(:ok, fn child, :ok ->
          case Cinema.FS.move_any(Path.join(path, child), free(inbox, child)) do
            :ok -> {:cont, :ok}
            {:error, reason} -> {:halt, {:error, "Couldn't move #{child}: #{inspect(reason)}"}}
          end
        end)

      with :ok <- result do
        File.rmdir(path)
        changed()
      end
    else
      {:error, _} = error -> error
      _ -> {:error, "This entry doesn't say which library it came from."}
    end
  end

  defp free(dir, name) do
    ext = Path.extname(name)
    base = Path.rootname(name)

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(fn
      1 -> Path.join(dir, name)
      n -> Path.join(dir, "#{base} (#{n})#{ext}")
    end)
    |> Enum.find(&(not File.exists?(&1)))
  end

  @doc "Deletes an entry for good."
  def delete(name) do
    with {:ok, path} <- path(name) do
      File.rm_rf!(path)
      changed()
    end
  end

  @doc "Deletes every entry."
  def empty do
    Enum.each(list(), &File.rm_rf!(Path.join(Paths.trash_dir(), &1.name)))
    changed()
  end

  @doc "Deletes the entries older than `days` (the `trash_days` setting)."
  def expire(days \\ Settings.get(:trash_days), now \\ DateTime.utc_now()) do
    cutoff = DateTime.add(now, -days * 86_400)
    old = Enum.filter(list(), &(DateTime.compare(&1.trashed_at, cutoff) == :lt))
    Enum.each(old, &File.rm_rf!(Path.join(Paths.trash_dir(), &1.name)))
    if old != [], do: changed()
    length(old)
  end

  defp changed, do: Phoenix.PubSub.broadcast(Cinema.PubSub, "trash", :trash_changed)
end
