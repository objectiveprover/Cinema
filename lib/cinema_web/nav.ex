defmodule CinemaWeb.Nav do
  @moduledoc """
  Gives every LiveView the `@nav` assign the page frame needs: the libraries
  (in their Home order) and the current path, for marking the active item.
  """
  import Phoenix.Component, only: [assign: 3]
  import Phoenix.LiveView, only: [attach_hook: 4, connected?: 1]

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Cinema.PubSub, "libraries")

    socket =
      socket
      |> assign(:nav, %{libraries: libraries(), path: "/"})
      |> attach_hook(:nav_path, :handle_params, fn _params, url, socket ->
        {:cont, assign(socket, :nav, %{socket.assigns.nav | path: URI.parse(url).path})}
      end)
      |> attach_hook(:nav_libraries, :handle_info, fn
        :libraries_changed, socket ->
          {:halt, assign(socket, :nav, %{socket.assigns.nav | libraries: libraries()})}

        _message, socket ->
          {:cont, socket}
      end)

    {:cont, socket}
  end

  defp libraries do
    for library <- Cinema.Libraries.list(),
        do: %{name: library.name, href: "/library/#{library.slug}"}
  end
end
