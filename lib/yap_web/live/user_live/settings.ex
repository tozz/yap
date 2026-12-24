defmodule YapWeb.UserLive.Settings do
  use YapWeb, :live_view

  on_mount {YapWeb.UserAuth, :require_sudo_mode}

  alias Yap.{Mailer, Users}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope}>
      <div class="container py-12">
        <div class="stack lg mx-auto max-w-lg">
          <h1>
            Account Settings <span class="subtitle">Manage your email address, password, and signed-in devices.</span>
          </h1>

          <div class="card stack">
            <p :if={!@email_enabled?} id="email-change-unavailable">
              Email changes are unavailable. Your current email is {@current_scope.user.email}.
            </p>
            <.form
              :if={@email_enabled?}
              for={@email_form}
              id="email_form"
              phx-submit="update_email"
              phx-change="validate_email"
              class="stack sm"
            >
              <.input
                field={@email_form[:email]}
                type="email"
                label="Email"
                autocomplete="username"
                spellcheck="false"
                required
              />
              <div class="form-actions">
                <button class="btn primary" phx-disable-with="Changing...">Change Email</button>
              </div>
            </.form>

            <.form
              for={@password_form}
              id="password_form"
              action={~p"/users/update-password"}
              method="post"
              phx-change="validate_password"
              phx-submit="update_password"
              phx-trigger-action={@trigger_submit}
              class="stack sm"
            >
              <input
                name={@password_form[:email].name}
                type="hidden"
                id="hidden_user_email"
                autocomplete="username"
                value={@current_scope.user.email}
              />
              <.input
                field={@password_form[:password]}
                type="password"
                label="New password"
                autocomplete="new-password"
                spellcheck="false"
                required
              />
              <.input
                field={@password_form[:password_confirmation]}
                type="password"
                label="Confirm new password"
                autocomplete="new-password"
                spellcheck="false"
              />
              <div class="cluster">
                <button class="btn primary" phx-disable-with="Saving...">Save Password</button>
              </div>
            </.form>
          </div>

          <section class="card stack">
            <h2>Signed-in devices</h2>
            <p>Logging out ends every session, including the one on this device.</p>
            <.form for={@logout_form} id="log_out_all_form" action={~p"/users/log-out-all"} method="delete">
              <div class="form-actions">
                <button type="submit" class="btn danger">Log out of all devices</button>
              </div>
            </.form>
          </section>
        </div>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    email_changeset = Users.change_user_email(user)
    password_changeset = Users.change_user_password(user)

    socket =
      socket
      |> assign(:email_enabled?, Mailer.enabled?())
      |> assign(:email_form, to_form(email_changeset))
      |> assign(:password_form, to_form(password_changeset))
      |> assign(:logout_form, to_form(%{}))
      |> assign(:trigger_submit, false)

    {:ok, socket}
  end

  @impl true
  def handle_event("validate_email", params, socket) do
    %{"user" => user_params} = params

    email_form =
      socket.assigns.current_scope.user
      |> Users.change_user_email(user_params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, email_form: email_form)}
  end

  def handle_event("update_email", params, socket) do
    %{"user" => user_params} = params

    update_url = &url(~p"/users/settings/confirm-email/#{&1}")

    case Users.request_email_change(socket.assigns.current_scope, user_params, update_url) do
      {:ok, _pid} ->
        info = "If you can use that address, you’ll receive a link there to confirm the change."
        {:noreply, put_flash(socket, :info, info)}

      {:error, :email_unavailable} ->
        {:noreply, assign(socket, :email_enabled?, false)}

      {:error, changeset} ->
        {:noreply, assign(socket, :email_form, to_form(changeset))}
    end
  end

  def handle_event("validate_password", params, socket) do
    %{"user" => user_params} = params

    password_form =
      socket.assigns.current_scope.user
      |> Users.change_user_password(user_params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, password_form: password_form)}
  end

  def handle_event("update_password", params, socket) do
    %{"user" => user_params} = params
    user = socket.assigns.current_scope.user

    case Users.change_user_password(user, user_params) do
      %{valid?: true} = changeset ->
        {:noreply, assign(socket, trigger_submit: true, password_form: to_form(changeset))}

      changeset ->
        {:noreply, assign(socket, password_form: to_form(changeset, action: :insert))}
    end
  end
end
