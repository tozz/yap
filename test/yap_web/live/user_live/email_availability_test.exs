defmodule YapWeb.UserLive.EmailAvailabilityTest do
  # Mail configuration is shared by the authentication tasks and LiveViews.
  use YapWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Yap.UsersFixtures

  alias Yap.{Mailer, Repo, Users}
  alias Yap.Users.{UserNotifier, UserToken}

  defp configure(key, value) do
    previous = Application.fetch_env(:yap, key)

    on_exit(fn ->
      case previous do
        {:ok, value} -> Application.put_env(:yap, key, value)
        :error -> Application.delete_env(:yap, key)
      end
    end)

    Application.put_env(:yap, key, value)
  end

  test "production email needs a sender, API key and a real host for account links" do
    vars = %{
      "DATABASE_URL" => "ecto://localhost/yap_test",
      "SECRET_KEY_BASE" => String.duplicate("x", 64),
      "PHX_HOST" => "planner.example.org",
      "YAP_MAIL_FROM" => "builds@example.org",
      "RESEND_API_KEY" => "test-only"
    }

    original = Map.new(vars, fn {key, _} -> {key, System.get_env(key)} end)

    on_exit(fn ->
      for {key, value} <- original do
        case value do
          nil -> System.delete_env(key)
          _ -> System.put_env(key, value)
        end
      end
    end)

    read = fn -> Config.Reader.read!("config/runtime.exs", env: :prod)[:yap] end
    System.put_env(vars)
    config = read.()
    assert config[Mailer][:adapter] == Swoosh.Adapters.Resend
    assert config[:mail_from] == vars["YAP_MAIL_FROM"]
    assert config[YapWeb.Endpoint][:url][:host] == vars["PHX_HOST"]

    for key <- ~w(PHX_HOST YAP_MAIL_FROM RESEND_API_KEY) do
      System.delete_env(key)
      assert is_nil(read.()[Mailer][:adapter])
      System.put_env(key, "  ")
      assert is_nil(read.()[Mailer][:adapter])
      System.put_env(key, vars[key])
    end

    System.put_env("PHX_HOST", "example.com")
    assert is_nil(read.()[Mailer][:adapter])
  end

  test "disabled mail leaves guest planning and password login available", %{conn: conn} do
    user = user_fixture() |> set_password()
    configure(Mailer, adapter: nil)

    {:ok, registration, _} = live(conn, ~p"/users/register")
    assert has_element?(registration, "#registration-unavailable a[href='/']")
    refute has_element?(registration, "#registration_form")

    {:ok, login, _} = live(conn, ~p"/users/log-in")
    assert has_element?(login, "#login-email-unavailable")
    refute has_element?(login, "#login_form_magic")
    refute has_element?(login, "a[href='/users/register']")
    refute has_element?(login, "a[href='/dev/mailbox']")

    password = form(login, "#login_form_password", user: %{email: user.email, password: valid_user_password()})
    assert redirected_to(submit_form(password, conn)) == ~p"/"
  end

  test "disabled mail leaves password and session management available", %{conn: conn} do
    %{conn: conn} = register_and_log_in_user(%{conn: conn})
    configure(Mailer, adapter: nil)

    {:ok, view, _} = live(conn, ~p"/users/settings")
    assert has_element?(view, "#email-change-unavailable")
    refute has_element?(view, "#email_form")
    assert has_element?(view, "#password_form")
    assert has_element?(view, "#log_out_all_form")
  end

  test "requests from stale forms cannot create users or email tokens when mail is disabled" do
    scope = user_scope_fixture()
    configure(Mailer, adapter: nil)
    email = unique_user_email()

    assert {:error, :email_unavailable} = Users.request_registration(%{email: email}, & &1)
    assert {:error, :email_unavailable} = Users.request_login_instructions(scope.user.email, & &1)
    assert {:error, :email_unavailable} = Users.request_email_change(scope, %{email: email}, & &1)
    refute Users.get_user_by_email(email)
    refute Repo.get_by(UserToken, user_id: scope.user.id)
  end

  test "account emails use the configured sender" do
    assert Mailer.adapter() == Swoosh.Adapters.Test
    configure(:mail_from, "builds@example.com")

    assert {:ok, %{from: {"YAP", "builds@example.com"}}} =
             UserNotifier.deliver_email_changed_notification("user@example.com")
  end
end
