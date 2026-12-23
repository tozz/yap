defmodule YapWeb.UserSessionController do
  use YapWeb, :controller

  alias Yap.Users
  alias YapWeb.UserAuth
  import YapWeb.UserAuth, only: [require_sudo_mode: 2]

  plug :require_sudo_mode, [minutes: -10] when action == :confirm_email

  # magic link login
  def create(conn, %{"user" => %{"token" => token} = user_params} = params) when is_binary(token) do
    case Users.login_user_by_magic_link(token) do
      {:ok, {user, tokens_to_disconnect}} ->
        UserAuth.disconnect_sessions(tokens_to_disconnect)
        info = if params["_action"] == "confirmed", do: "User confirmed successfully.", else: "Welcome back!"

        conn
        |> put_flash(:info, info)
        |> UserAuth.log_in_user(user, user_params)

      _ ->
        conn
        |> put_flash(:error, "The link is invalid or it has expired.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  # email + password login
  def create(conn, %{"user" => %{"email" => email} = user_params}) when is_binary(email) do
    conn = enforce_password_response_time(conn)

    if user = Users.get_user_by_email_and_password(email, user_params["password"]) do
      conn
      |> put_flash(:info, "Welcome back!")
      |> UserAuth.log_in_user(user, user_params)
    else
      conn
      |> put_flash(:email, String.slice(email, 0, 160))
      |> invalid_credentials()
    end
  end

  def create(conn, _params), do: invalid_credentials(conn)

  defp enforce_password_response_time(conn) do
    min_ms = Application.fetch_env!(:yap, :password_check_min_ms)
    deadline = System.monotonic_time(:millisecond) + min_ms

    register_before_send(conn, fn conn ->
      remaining_ms = deadline - System.monotonic_time(:millisecond)

      if remaining_ms > 0 do
        Process.sleep(remaining_ms)
      end

      conn
    end)
  end

  defp invalid_credentials(conn) do
    conn
    |> put_flash(:error, "Invalid email or password")
    |> redirect(to: ~p"/users/log-in")
  end

  def update_password(conn, %{"user" => user_params}) do
    scope = conn.assigns.current_scope

    case Users.update_user_password_and_session(scope, get_session(conn, :user_token), user_params) do
      {:ok, {token, revoked_tokens}} ->
        UserAuth.disconnect_sessions(revoked_tokens)

        conn
        |> UserAuth.store_user_session(scope.user, token)
        |> delete_session(:user_return_to)
        |> put_flash(:info, "Password updated successfully!")
        |> redirect(to: ~p"/users/settings")

      {:error, %Ecto.Changeset{}} ->
        conn
        |> put_flash(:error, "Please check the new password and its confirmation.")
        |> redirect(to: ~p"/users/settings")

      {:error, :invalid_session} ->
        conn
        |> put_flash(:error, "Please log in again to change your password.")
        |> redirect(to: ~p"/users/log-in")
    end
  end

  def confirm_email(conn, %{"token" => token}) do
    conn =
      case Users.update_user_email(conn.assigns.current_scope.user, token) do
        {:ok, _user} -> put_flash(conn, :info, "Email changed successfully.")
        {:error, _reason} -> put_flash(conn, :error, "Email change link is invalid or it has expired.")
      end

    redirect(conn, to: ~p"/users/settings")
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end

  def delete_all(conn, _params) do
    conn
    |> put_flash(:info, "Logged out of all devices.")
    |> UserAuth.log_out_all_devices()
  end
end
