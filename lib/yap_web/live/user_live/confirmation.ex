defmodule YapWeb.UserLive.Confirmation do
  use YapWeb, :live_view

  alias Yap.Users

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="container py-12">
        <div class="card stack mx-auto max-w-md">
          <h1>Welcome {@user.email}</h1>

          <.form
            :if={!@user.confirmed_at}
            for={@form}
            id="confirmation_form"
            phx-mounted={JS.focus_first()}
            action={~p"/users/log-in?_action=confirmed"}
            class="stack sm"
          >
            <input type="hidden" name={@form[:token].name} value={@form[:token].value} />
            <button
              name={@form[:remember_me].name}
              value="true"
              class="btn primary block"
            >
              Confirm and stay logged in
            </button>
            <button name={@form[:remember_me].name} value="false" class="btn soft block">
              Confirm and log in only this time
            </button>
          </.form>

          <.form
            :if={@user.confirmed_at}
            for={@form}
            id="login_form"
            phx-mounted={JS.focus_first()}
            action={~p"/users/log-in"}
            class="stack sm"
          >
            <input type="hidden" name={@form[:token].name} value={@form[:token].value} />
            <%= if @current_scope && @current_scope.user.id == @user.id do %>
              <button class="btn primary block">
                Log in
              </button>
            <% else %>
              <button
                name={@form[:remember_me].name}
                value="true"
                class="btn primary block"
              >
                Keep me logged in on this device
              </button>
              <button name={@form[:remember_me].name} value="false" class="btn soft block">
                Log me in only this time
              </button>
            <% end %>
          </.form>

          <p :if={!@user.confirmed_at} class="alert">
            Tip: If you prefer passwords, you can enable them in the user settings.
          </p>
        </div>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    if user = Users.get_user_by_magic_link_token(token) do
      form = to_form(%{"token" => token}, as: "user")

      {:ok, assign(socket, user: user, form: form)}
    else
      {:ok,
       socket
       |> put_flash(:error, "Magic link is invalid or it has expired.")
       |> push_navigate(to: ~p"/users/log-in")}
    end
  end
end
