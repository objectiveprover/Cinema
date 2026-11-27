defmodule CinemaWeb.CoreComponents do
  @moduledoc "Small building blocks shared by every page."
  use Phoenix.Component

  alias Phoenix.LiveView.JS

  @doc "A flash message; click to dismiss."
  attr :flash, :map, default: %{}
  attr :kind, :atom, values: [:info, :error]

  def flash(assigns) do
    ~H"""
    <div
      :if={msg = Phoenix.Flash.get(@flash, @kind)}
      id={"flash-#{@kind}"}
      role="alert"
      class={["flash", @kind == :error && "flash--error"]}
      phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> JS.hide(to: "#flash-#{@kind}")}
    >
      <p>{msg}</p>
    </div>
    """
  end

  @doc """
  A modal dialog over the page, for edits that need a long list or several
  fields, so the page's layout stays as it is. Render it only while it's
  open (from an assign): it opens itself when it appears, and Escape, a
  click outside it or a `Cancel` button with `phx-click={@on_close}` push
  `on_close`, which should clear that assign.
  """
  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :on_close, :string, required: true
  slot :subtitle
  slot :inner_block, required: true

  def modal(assigns) do
    ~H"""
    <dialog
      id={@id}
      class="modal"
      phx-hook=".Modal"
      phx-mounted={JS.ignore_attributes(["open"])}
      data-close={@on_close}
      aria-labelledby={"#{@id}-title"}
    >
      <div class="modal__panel">
        <h2 id={"#{@id}-title"} class="modal__title">{@title}</h2>
        <p :if={@subtitle != []} class="modal__subtitle muted">{render_slot(@subtitle)}</p>
        {render_slot(@inner_block)}
      </div>
    </dialog>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Modal">
      export default {
        mounted() {
          const close = () => this.pushEvent(this.el.dataset.close, {})
          this.el.addEventListener("cancel", (event) => { event.preventDefault(); close() })
          // The dialog has no padding, so a click on the dialog itself is a click outside the panel.
          this.el.addEventListener("click", (event) => { if (event.target === this.el) close() })
          this.el.showModal()
        },
        updated() {
          if (!this.el.open) this.el.showModal()
        }
      }
    </script>
    """
  end

  @doc """
  One option of a popup: a label on the left, its controls on the right,
  a line between options. Popups hold a page's actions as these rows.
  """
  attr :label, :string, required: true
  slot :inner_block, required: true

  def modal_row(assigns) do
    ~H"""
    <div class="modal-row">
      <p class="label">{@label}</p>
      <div class="modal-row__body">{render_slot(@inner_block)}</div>
    </div>
    """
  end
end
