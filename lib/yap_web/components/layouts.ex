defmodule YapWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use YapWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  Renders the application shell: frame, header, navigation and the main
  landmark, with the page's content in the slot.

  Pass `current_scope` so the navigation can show the signed-in state.

  ## Examples

      <Layouts.app flash={@flash} current_scope={@current_scope}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://hexdocs.pm/phoenix/scopes.html)"

  attr :account, :boolean, default: false
  slot :planner_bar
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <dialog
      id="app-width-notice"
      class="app-width-notice"
      phx-update="ignore"
      closedby="none"
      aria-labelledby="app-width-title"
    >
      <span class="icon compass" aria-hidden="true" />
      <h1 id="app-width-title">YAP needs a wider window</h1>
      <p>Widen your browser to at least 768 pixels or open YAP on a larger screen.</p>
    </dialog>

    <a class="skip-link" href="#main-content">{gettext("Skip to content")}</a>

    <div class={["app", (@account or @planner_bar != []) && "yap"]}>
      <header class="app-header">
        <%= if @account or @planner_bar != [] do %>
          <div class="app-header-inner">
            <.link navigate={~p"/"} class="app-brand" aria-label="YAP · Yet Another Planner">
              <span class="icon compass" aria-hidden="true" /> YAP
            </.link>
            <span class="app-game">Path of Exile 2</span>
            <%= if @account do %>
              <nav class="app-planner-nav" aria-label="Planner">
                <.link navigate={~p"/"}>Back to planner</.link>
                <.link :if={@current_scope} href={~p"/builds"}>My builds</.link>
              </nav>
            <% else %>
              {render_slot(@planner_bar)}
            <% end %>
            <%= if @current_scope do %>
              <button id="account-menu-toggle" class="btn ghost icon-only" popovertarget="account-menu" aria-label="Account">
                <span class="icon fa-light-user" aria-hidden="true" />
              </button>
              <nav popover id="account-menu" class="app-account" aria-label="Account">
                <span>{@current_scope.user.email}</span>
                <.link navigate={~p"/users/settings"}>Settings</.link>
                <.link href={~p"/users/log-out"} method="delete">Log out</.link>
              </nav>
            <% else %>
              <.link
                :if={!@account}
                id="planner-login"
                navigate={~p"/users/log-in"}
                class="btn soft app-login"
                aria-label="Log in"
              >
                <span class="icon fa-light-user" aria-hidden="true" /><span>Log in</span>
              </.link>
            <% end %>
          </div>
        <% else %>
          <div class="app-header-inner">
            <.link navigate={~p"/"} class="font-semibold no-underline">YAP</.link>

            <nav class="app-authed-navigation cluster" aria-label={gettext("Account")}>
              <%= if @current_scope do %>
                <span class="text-sm text-muted">{@current_scope.user.email}</span>
                <.link navigate={~p"/users/settings"} class="text-sm">{gettext("Settings")}</.link>
                <.link href={~p"/users/log-out"} method="delete" class="text-sm">
                  {gettext("Log out")}
                </.link>
              <% else %>
                <.link :if={Yap.Mailer.enabled?()} navigate={~p"/users/register"} class="text-sm">{gettext("Register")}</.link>
                <.link navigate={~p"/users/log-in"} class="text-sm">{gettext("Log in")}</.link>
              <% end %>
            </nav>
          </div>
        <% end %>
      </header>

      <main id="main-content" class="app-main" tabindex="-1">
        {render_slot(@inner_block)}
      </main>
    </div>

    <div class="app-effects" inert />

    <.flash_group flash={@flash} />
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={JS.remove_attribute("hidden")}
        phx-connected={JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={JS.remove_attribute("hidden")}
        phx-connected={JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
      </.flash>
    </div>
    """
  end
end
