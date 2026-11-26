defmodule Cinema.Paths do
  @moduledoc """
  Where Cinema keeps things. Everything that belongs to the library lives in
  the Media root (config `media_dir`), so the whole directory can move to
  another machine; only throwaway working files go in the cache directory.
  """

  @key {__MODULE__, :media_dir}

  @doc "Sets the Media root for this run (done once at startup)."
  def put_media_dir(dir), do: :persistent_term.put(@key, dir)

  def media_dir, do: :persistent_term.get(@key)
  def main_db, do: Path.join(media_dir(), "cinema.db")
  def metadata_dir, do: Path.join(media_dir(), "metadata")
  def metadata_db, do: Path.join(metadata_dir(), "metadata.db")
  def images_dir, do: Path.join(metadata_dir(), "images")
  def subtitles_dir, do: Path.join(metadata_dir(), "subtitles")
  def inbox_root, do: Path.join(media_dir(), "Inbox")
  def trash_dir, do: Path.join(inbox_root(), ".trash")

  @doc "An absolute path for a path stored relative to the Media root."
  def absolute(relative), do: Path.join(media_dir(), relative)

  @doc "A path relative to the Media root, for storing in the database."
  def relative(absolute), do: Path.relative_to(absolute, media_dir())

  @doc "Throwaway working files (HLS segments), `$XDG_CACHE_HOME/cinema`."
  def cache_dir, do: Path.join(xdg("XDG_CACHE_HOME", ".cache"), "cinema")

  @doc "Data that isn't config, secret or library: `$XDG_DATA_HOME/cinema`."
  def data_dir, do: Path.join(xdg("XDG_DATA_HOME", ".local/share"), "cinema")

  defp xdg(var, default) do
    case System.get_env(var) do
      blank when blank in [nil, ""] -> Path.join(System.user_home!(), default)
      dir -> dir
    end
  end
end
