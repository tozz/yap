defmodule YapWeb.UserLive.Login do
  use YapWeb, :live_view

  alias Yap.Users

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="container py-12">
        <div class="card stack mx-auto max-w-md">
          <h1>
            Log in
            <span class="subtitle">
              <%= if @current_scope do %>
                You need to reauthenticate to perform sensitive actions on your account.
              <% else %>
                Don't have an account? <.link navigate={~p"/users/register"}>Sign up</.link> for an account now.
              <% end %>
            </span>
          </h1>

          <div :if={local_mail_adapter?()} class="alert info">
            <span class="icon fa-light-circle-info" aria-hidden="true" />
            <div class="body">
              <p class="title">You are running the local mail adapter.</p>
              <p class="message">
                To see sent emails, visit <.link href="/dev/mailbox">the mailbox page</.link>.
              </p>
            </div>
          </div>

          <.form
            :let={f}
            for={@form}
            id="login_form_magic"
            action={~p"/users/log-in"}
            phx-submit="submit_magic"
            class="stack sm"
          >
            <.input
              readonly={!!@current_scope}
              field={f[:email]}
              type="email"
              label="Email"
              autocomplete="username"
              spellcheck="false"
              required
              phx-mounted={JS.focus()}
            />
            <button class="btn primary block">Log in with email</button>
          </.form>

          <div class="divider">
            <span class="line"></span>
            <span class="text">or</span>
            <span class="line"></span>
          </div>

          <.form
            :let={f}
            for={@form}
            id="login_form_password"
            action={~p"/users/log-in"}
            class="stack sm"
          >
            <.input
              readonly={!!@current_scope}
              field={f[:email]}
              type="email"
              label="Email"
              autocomplete="username"
              spellcheck="false"
              required
            />
            <.input
              field={@form[:password]}
              type="password"
              label="Password"
              autocomplete="current-password"
              spellcheck="false"
            />
            <button class="btn primary block" name={@form[:remember_me].name} value="true">
              Log in and stay logged in
            </button>
            <button class="btn soft block" name={@form[:remember_me].name} value="false">
              Log in only this time
            </button>
          </.form>
        </div>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    email =
      Phoenix.Flash.get(socket.assigns.flash, :email) ||
        get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)])

    form = to_form(%{"email" => email}, as: "user")

    {:ok, assign(socket, :form, form)}
  end

  @impl true
  def handle_event("submit_magic", %{"user" => %{"email" => email}}, socket) do
    {:ok, _pid} = Users.request_login_instructions(email, &url(~p"/users/log-in/#{&1}"))

    info =
      "If your email is in our system, you will receive instructions for logging in shortly."

    {:noreply,
     socket
     |> put_flash(:info, info)
     |> push_navigate(to: ~p"/users/log-in")}
  end

  defp local_mail_adapter? do
    Application.get_env(:yap, Yap.Mailer)[:adapter] == Swoosh.Adapters.Local
  end
end
