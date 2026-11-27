defmodule CinemaWeb.Router do
  use CinemaWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {CinemaWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/progress", CinemaWeb do
    pipe_through :api
    post "/", ProgressController, :create
  end

  scope "/images", CinemaWeb do
    get "/:size/:file", ImageController, :show
  end

  scope "/stream/:file/:session", CinemaWeb do
    get "/master.m3u8", StreamController, :master
    get "/v/index.m3u8", StreamController, :video_playlist
    get "/v/init.mp4", StreamController, :init
    get "/v/:n", StreamController, :segment
    get "/sdr/index.m3u8", StreamController, :sdr_playlist
    get "/sdr/init.mp4", StreamController, :init, assigns: %{video: :sdr}
    get "/sdr/:n", StreamController, :segment, assigns: %{video: :sdr}
    get "/a/:track/index.m3u8", StreamController, :audio_playlist
    get "/a/:track/init.mp4", StreamController, :init
    get "/a/:track/:n", StreamController, :segment
    get "/s/:track/index.m3u8", StreamController, :subtitle_playlist
    get "/s/:track/subtitles.vtt", StreamController, :subtitles
  end

  scope "/", CinemaWeb do
    pipe_through :browser

    live_session :default, on_mount: CinemaWeb.Nav do
      live "/", HomeLive, :index
      live "/library/:slug", LibraryLive, :index
      live "/movies/:id", MovieLive, :show
      live "/shows/:id", ShowLive, :show
      live "/shows/:id/s/:season/e/:episode", ShowLive, :episode
      live "/config", ConfigLive, :index
      live "/config/:tab", ConfigLive, :index
    end
  end
end
