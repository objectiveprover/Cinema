defmodule CinemaWeb.ImageController do
  @moduledoc """
  `GET /images/:size/:file`: an image from the metadata store, downloaded
  first if it isn't there yet. Image files never change, so they're cached
  for good.
  """
  use CinemaWeb, :controller

  @file_name ~r/^[A-Za-z0-9_-]+\.(jpg|jpeg|png|svg|webp)$/

  def show(conn, %{"size" => size, "file" => file}) do
    with true <- size in Cinema.Images.all_sizes() and Regex.match?(@file_name, file),
         {:ok, path} <- Cinema.Metadata.image("/" <> file, size) do
      conn
      |> put_resp_header("cache-control", "public, max-age=31536000, immutable")
      |> put_resp_content_type(MIME.from_path(path), nil)
      |> send_file(200, path)
    else
      _ -> send_resp(conn, 404, "")
    end
  end
end
