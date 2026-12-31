defmodule YapWeb.UserLive.Confirmation do
  use YapWeb, :live_view

  alias Yap.Users

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} account>
      <div class="account-page">
        <section class="panel" aria-labelledby="account-title">
          <header>
            <h1 id="account-title">{@page_title}</h1>
            <p>{@user.email}</p>
          </header>
          <.form
            :if={!@user.confirmed_at}
            for={@form}
            id="confirmation_form"
            phx-mounted={JS.focus_first()}
            action={~p"/users/log-in?_action=confirmed"}
          >
            <.input type="hidden" field={@form[:token]} />
            <div class="form-actions">
              <button name={@form[:remember_me].name} value="true" class="btn primary block">
                Confirm and stay logged in
              </button>
              <button name={@form[:remember_me].name} value="false" class="btn soft block">
                Confirm and log in only this time
              </button>
            </div>
          </.form>
          <.form
            :if={@user.confirmed_at}
            for={@form}
            id="login_form"
            phx-mounted={JS.focus_first()}
            action={~p"/users/log-in"}
          >
            <.input type="hidden" field={@form[:token]} />
            <div class="form-actions">
              <%= if @current_scope && @current_scope.user.id == @user.id do %>
                <button class="btn primary block">Log in</button>
              <% else %>
                <button name={@form[:remember_me].name} value="true" class="btn primary block">
                  Keep me logged in on this device
                </button>
                <button name={@form[:remember_me].name} value="false" class="btn soft block">
                  Log me in only this time
                </button>
              <% end %>
            </div>
          </.form>
          <p :if={!@user.confirmed_at}>You can add a password later in your account settings.</p>
        </section>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    if user = Users.get_user_by_magic_link_token(token) do
      form = to_form(%{"token" => token}, as: "user")

      title = if user.confirmed_at, do: "Welcome back", else: "Confirm your account"
      {:ok, assign(socket, user: user, form: form, page_title: title)}
    else
      {:ok,
       socket
       |> put_flash(:error, "Magic link is invalid or it has expired.")
       |> push_navigate(to: ~p"/users/log-in")}
    end
  end
end
