defmodule Cinema.LibraryFixtures do
  @moduledoc """
  Real (tiny) video files in a fresh Media directory, imported through the
  real pipeline against the fake TMDB.
  """
  import ExUnit.Assertions
  alias Cinema.{Import, Libraries, Paths}
  alias Cinema.Import.{Release, Run}

  @fixtures Path.expand("../../tmp/test/fixtures", __DIR__)

  @doc "Makes the sample clips once (1 s, small and 1080p)."
  def ensure_clips do
    File.mkdir_p!(@fixtures)

    for {name, args} <- clips(), not File.exists?(Path.join(@fixtures, name)) do
      tmp = Path.join(@fixtures, "tmp-" <> name)
      {_, 0} = System.cmd("ffmpeg", ["-y", "-v", "error" | args] ++ [tmp])
      File.rename!(tmp, Path.join(@fixtures, name))
    end

    :ok
  end

  defp clips do
    [
      {"small.mkv",
       ~w(-f lavfi -i testsrc=size=320x240:rate=24 -f lavfi -i sine -t 1 -c:v libx264 -pix_fmt yuv420p -c:a aac)},
      {"hd.mkv",
       ~w(-f lavfi -i testsrc=size=1920x1080:rate=24 -f lavfi -i sine -t 1 -c:v libx264 -pix_fmt yuv420p -c:a aac)},
      # 20 s clips with a keyframe every 2 s and B-frames, for streaming.
      {"h264.mkv",
       ~w(-f lavfi -i testsrc2=size=320x180:rate=24 -f lavfi -i sine=frequency=440 -t 20 -c:v libx264 -g 48 -bf 2
          -pix_fmt yuv420p -c:a aac -ac 2 -metadata:s:a:0 language=eng)},
      {"hevc10.mkv",
       ~w(-f lavfi -i testsrc2=size=320x180:rate=24 -f lavfi -i sine -f lavfi -i sine=frequency=880 -t 20
          -map 0 -map 1 -map 2 -c:v libx265 -x265-params log-level=error:keyint=48:min-keyint=48
          -pix_fmt yuv420p10le -c:a ac3 -metadata:s:a:0 language=eng -metadata:s:a:1 language=jpn)},
      {"hdr10.mkv",
       ~w(-f lavfi -i testsrc2=size=320x180:rate=24 -f lavfi -i sine -t 20 -c:v libx265
          -x265-params log-level=error:keyint=48:min-keyint=48
          -vf setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc,format=yuv420p10le
          -c:a ac3)},
      {"long.mkv",
       ~w(-f lavfi -i testsrc2=size=320x180:rate=24 -t 90 -c:v libx264 -g 48 -pix_fmt yuv420p)},
      {"mpeg4.mkv",
       ~w(-f lavfi -i testsrc2=size=320x180:rate=25 -f lavfi -i sine -t 20 -c:v mpeg4 -g 250 -c:a flac)}
    ]
  end

  @doc "An empty Media directory with the default libraries, and the fake TMDB."
  def fresh_media(_context \\ %{}) do
    File.rm_rf!(Paths.media_dir())
    Libraries.ensure_defaults()
    Cinema.Settings.load()
    Req.Test.stub(Cinema.Metadata.TMDB, &Cinema.FakeTMDB.call/1)
    :ok
  end

  def library(name), do: Enum.find(Libraries.list(), &(&1.name == name))

  @doc """
  Puts files in a library's inbox: `{path, content}`, where content is
  `:video`, `:hd`, `{:clip, name}`, `{:titled, title}` (the small clip with
  a title stored inside) or text.
  """
  def drop(library_name, files) do
    inbox = Libraries.inbox(library(library_name))

    for {path, content} <- files do
      dest = Path.join(inbox, path)
      File.mkdir_p!(Path.dirname(dest))

      case content do
        :video -> File.cp!(Path.join(@fixtures, "small.mkv"), dest)
        :hd -> File.cp!(Path.join(@fixtures, "hd.mkv"), dest)
        {:clip, name} -> File.cp!(Path.join(@fixtures, name), dest)
        {:titled, title} -> titled(Path.join(@fixtures, "small.mkv"), title, dest)
        text -> File.write!(dest, text)
      end
    end
  end

  defp titled(source, title, dest) do
    args = ["-i", source, "-map", "0", "-c", "copy", "-metadata", "title=" <> title]
    {_, 0} = System.cmd("ffmpeg", ["-y", "-v", "error" | args] ++ [dest])
  end

  @doc "Imports a release now; returns the item."
  def import!(library_name, release) do
    library = library(library_name)
    inbox = Libraries.inbox(library)
    files = Release.files(Path.join(inbox, release), inbox)
    {:ok, item} = Import.enqueue_release(library, release, Release.fingerprint(files))
    Run.run(item)
  end

  @doc "Drops one video and imports it, which must succeed."
  def imported!(library_name, path) do
    drop(library_name, [{path, :video}])
    item = import!(library_name, hd(Path.split(path)))
    assert item.status == "done", inspect(Map.take(item, [:status, :message, :files]))
    item
  end

  @doc "Files in a library's directory, relative to it."
  def library_files(library_name) do
    dir = Libraries.dir(library(library_name))

    Path.wildcard(Path.join(dir, "**/*"))
    |> Enum.reject(&File.dir?/1)
    |> Enum.map(&Path.relative_to(&1, dir))
    |> Enum.sort()
  end

  def trash_files do
    Path.wildcard(Path.join(Paths.trash_dir(), "**/*"))
    |> Enum.reject(&File.dir?/1)
    |> Enum.map(&Path.basename/1)
  end
end
