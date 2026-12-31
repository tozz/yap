defmodule YapWeb.UserLive.Registration do
  use YapWeb, :live_view

  alias Yap.{Mailer, Users}
  alias Yap.Users.User

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} account>
      <div class="account-page">
        <section class="panel" aria-labelledby="account-title">
          <header>
            <h1 id="account-title">Register for YAP</h1>
            <p>Already have an account? <.link navigate={~p"/users/log-in"}>Log in</.link></p>
          </header>
          <p :if={!@email_enabled?} id="registration-unavailable">
            Registration is unavailable because email delivery is disabled.
            <.link navigate={~p"/"}>Continue as a guest</.link>
          </p>
          <.form
            :if={@email_enabled?}
            for={@form}
            id="registration_form"
            phx-submit="save"
            phx-change="validate"
            class="stack"
          >
            <.input
              field={@form[:email]}
              type="email"
              label="Email"
              description="We’ll send you a link to confirm your account."
              autocomplete="username"
              spellcheck="false"
              required
              phx-mounted={JS.focus()}
            />
            <div class="form-actions">
              <button phx-disable-with="Creating account…" class="btn primary block">Create an account</button>
            </div>
          </.form>
        </section>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: %{user: user}}} = socket)
      when not is_nil(user) do
    {:ok, redirect(socket, to: YapWeb.UserAuth.signed_in_path(socket))}
  end

  def mount(_params, _session, socket) do
    changeset = Users.change_user_email(%User{})

    socket = socket |> assign(page_title: "Register", email_enabled?: Mailer.enabled?()) |> assign_form(changeset)
    {:ok, socket, temporary_assigns: [form: nil]}
  end

  @impl true
  def handle_event("save", %{"user" => user_params}, socket) do
    case Users.request_registration(user_params, &url(~p"/users/log-in/#{&1}")) do
      {:ok, _pid} ->
        {:noreply,
         socket
         |> put_flash(:info, "Check your email for a link to continue.")
         |> push_navigate(to: ~p"/users/log-in")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_form(socket, changeset)}

      {:error, :email_unavailable} ->
        {:noreply, assign(socket, :email_enabled?, false)}
    end
  end

  def handle_event("validate", %{"user" => user_params}, socket) do
    changeset = Users.change_user_email(%User{}, user_params)
    {:noreply, assign_form(socket, Map.put(changeset, :action, :validate))}
  end

  defp assign_form(socket, %Ecto.Changeset{} = changeset) do
    form = to_form(changeset, as: "user")
    assign(socket, form: form)
  end
end
