defmodule YapWeb.UserLive.Login do
  use YapWeb, :live_view

  alias Yap.{Mailer, Users}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="container py-12">
        <div class="card stack mx-auto max-w-md">
          <h1>
            Log in
            <span :if={@current_scope || @mail_adapter} class="subtitle">
              <%= if @current_scope do %>
                You need to reauthenticate to perform sensitive actions on your account.
              <% else %>
                Don't have an account? <.link navigate={~p"/users/register"}>Sign up</.link> for an account now.
              <% end %>
            </span>
          </h1>

          <p :if={!@mail_adapter} id="login-email-unavailable">
            Email login and registration are unavailable. Use your password to log in.
          </p>

          <div :if={@mail_adapter == Swoosh.Adapters.Local} class="alert info">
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
            :if={@mail_adapter}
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
            <div class="form-actions">
              <button class="btn primary block">Log in with email</button>
            </div>
          </.form>

          <div :if={@mail_adapter} class="divider">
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

    {:ok, assign(socket, form: form, mail_adapter: Mailer.adapter())}
  end

  @impl true
  def handle_event("submit_magic", %{"user" => %{"email" => email}}, socket) do
    case Users.request_login_instructions(email, &url(~p"/users/log-in/#{&1}")) do
      {:ok, _pid} ->
        info = "If your email is in our system, you will receive instructions for logging in shortly."

        {:noreply,
         socket
         |> put_flash(:info, info)
         |> push_navigate(to: ~p"/users/log-in")}

      {:error, :email_unavailable} ->
        {:noreply, assign(socket, :mail_adapter, nil)}
    end
  end
end
