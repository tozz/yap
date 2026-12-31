defmodule YapWeb.UserLive.Login do
  use YapWeb, :live_view

  alias Yap.{Mailer, Users}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} account>
      <div class="account-page">
        <section class="panel" aria-labelledby="account-title">
          <header>
            <h1 id="account-title">{if @current_scope, do: "Confirm your identity", else: "Log in"}</h1>
            <p :if={@current_scope}>You need to reauthenticate to make changes to your account.</p>
            <p :if={!@current_scope && @mail_adapter}>
              New to YAP? <.link navigate={~p"/users/register"}>Sign up</.link>
            </p>
          </header>

          <p :if={!@mail_adapter} id="login-email-unavailable">
            Email login and registration are unavailable. Use your password to log in.
          </p>
          <div
            :if={@mail_adapter}
            id="login-methods"
            class="tabs"
            role="group"
            aria-label="Login method"
            phx-hook=".LoginMethods"
          >
            <button
              type="button"
              class="tab"
              id="method-email"
              aria-controls="login_form_magic"
              aria-pressed={to_string(!@password?)}
              phx-click={choose("email", "password")}
            >Email link</button>
            <button
              type="button"
              class="tab"
              id="method-password"
              aria-controls="login_form_password"
              aria-pressed={to_string(@password?)}
              phx-click={choose("password", "email")}
            >Password</button>
          </div>
          <script :type={Phoenix.LiveView.ColocatedHook} name=".LoginMethods">
            export default {
              mounted() {
                // Both forms submit independently. Copy even an empty value
                // before the pressed tab changes, including browser autofill.
                const email = tab => document.getElementById(tab.getAttribute("aria-controls")).elements["user[email]"];
                this.switchMethod = event => {
                  const next = event.target.closest("button[aria-controls]");
                  const active = this.el.querySelector('[aria-pressed="true"]');
                  if (next && active && next !== active) email(next).value = email(active).value;
                };
                this.el.addEventListener("click", this.switchMethod);
              },
              destroyed() {
                this.el.removeEventListener("click", this.switchMethod);
              },
            };
          </script>
          <.form
            :let={f}
            :if={@mail_adapter}
            for={@form}
            id="login_form_magic"
            action={~p"/users/log-in"}
            phx-submit="submit_magic"
          >
            <.input
              readonly={!!@current_scope}
              field={f[:email]}
              type="email"
              label="Email"
              autocomplete="username"
              spellcheck="false"
              required
              phx-mounted={!@password? && JS.focus()}
            />
            <div class="form-actions">
              <button class="btn primary block" phx-disable-with="Sending link…">Log in with email</button>
            </div>
            <p :if={@mail_adapter == Swoosh.Adapters.Local} class="mailbox">
              Local mail is enabled. <.link href="/dev/mailbox">Open the mailbox</.link>
            </p>
          </.form>
          <.form
            :let={f}
            for={@form}
            id="login_form_password"
            action={~p"/users/log-in"}
          >
            <.input
              readonly={!!@current_scope}
              field={f[:email]}
              type="email"
              label="Email"
              autocomplete="username"
              spellcheck="false"
              required
              phx-mounted={!@mail_adapter && JS.focus()}
            />
            <.input
              field={f[:password]}
              type="password"
              label="Password"
              autocomplete="current-password"
              spellcheck="false"
              required
              phx-mounted={@password? && JS.focus()}
            />
            <div class="form-actions">
              <button class="btn primary block" name={f[:remember_me].name} value="true">
                Log in and stay logged in
              </button>
              <button class="btn soft block" name={f[:remember_me].name} value="false">
                Log in only this time
              </button>
            </div>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end

  defp choose(active, other) do
    JS.set_attribute({"aria-pressed", "true"}, to: "#method-#{active}")
    |> JS.set_attribute({"aria-pressed", "false"}, to: "#method-#{other}")
  end

  @impl true
  def mount(_params, _session, socket) do
    email =
      Phoenix.Flash.get(socket.assigns.flash, :email) ||
        get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)])

    form = to_form(%{"email" => email}, as: "user")

    retry? = is_binary(Phoenix.Flash.get(socket.assigns.flash, :email))
    {:ok, assign(socket, page_title: "Log in", form: form, password?: retry?, mail_adapter: Mailer.adapter())}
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
        form = to_form(%{"email" => email}, as: "user")
        {:noreply, assign(socket, mail_adapter: nil, form: form)}
    end
  end
end
