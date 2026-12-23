defmodule YapWeb.UserSessionControllerTest do
  use YapWeb.ConnCase, async: true

  import Yap.UsersFixtures
  alias Yap.Users

  @remember_me_cookie "_yap_web_user_remember_me"

  setup do
    %{unconfirmed_user: unconfirmed_user_fixture(), user: user_fixture()}
  end

  describe "POST /users/log-in - email and password" do
    test "logs the user in", %{conn: conn, user: user} do
      user = set_password(user)
      min_ms = Application.fetch_env!(:yap, :password_check_min_ms)
      started = System.monotonic_time(:millisecond)

      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"email" => user.email, "password" => valid_user_password()}
        })

      assert System.monotonic_time(:millisecond) - started >= min_ms
      assert get_session(conn, :user_token)
      assert redirected_to(conn) == ~p"/"

      # Now do a logged in request and assert on the menu
      conn = get(conn, ~p"/")
      response = html_response(conn, 200)
      assert response =~ user.email
      assert response =~ ~p"/users/settings"
      assert response =~ ~p"/users/log-out"
    end

    test "logs the user in with remember me", %{conn: conn, user: user} do
      user = set_password(user)

      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{
            "email" => user.email,
            "password" => valid_user_password(),
            "remember_me" => "true"
          }
        })

      assert conn.resp_cookies["_yap_web_user_remember_me"]
      assert redirected_to(conn) == ~p"/"
    end

    test "only this time clears a previous remember-me choice", %{conn: conn, user: user} do
      user = set_password(user)
      credentials = %{"email" => user.email, "password" => valid_user_password()}
      remembered = post(conn, ~p"/users/log-in", %{"user" => Map.put(credentials, "remember_me", "true")})
      result = post(recycle(remembered), ~p"/users/log-in", %{"user" => Map.put(credentials, "remember_me", "false")})

      assert Users.get_user_by_session_token(get_session(result, :user_token))
      refute get_session(result, :user_remember_me)
      assert %{max_age: 0} = result.resp_cookies[@remember_me_cookie]

      reopened = result |> recycle() |> Plug.Test.delete_req_cookie("_yap_key")
      assert redirected_to(get(reopened, ~p"/users/settings")) == ~p"/users/log-in"
    end

    test "logs the user in with return to", %{conn: conn, user: user} do
      user = set_password(user)

      conn =
        conn
        |> init_test_session(user_return_to: "/foo/bar")
        |> post(~p"/users/log-in", %{
          "user" => %{
            "email" => user.email,
            "password" => valid_user_password()
          }
        })

      assert redirected_to(conn) == "/foo/bar"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Welcome back!"
    end

    test "all password failures give the same response", %{conn: conn, user: user} do
      password_user = set_password(user)
      passwordless_user = user_fixture()

      min_ms = Application.fetch_env!(:yap, :password_check_min_ms)

      for email <- [password_user.email, passwordless_user.email, unique_user_email()],
          password <- ["invalid_password", "", String.duplicate("x", 512), nil] do
        started = System.monotonic_time(:millisecond)
        result = post(conn, ~p"/users/log-in", %{"user" => %{"email" => email, "password" => password}})

        assert System.monotonic_time(:millisecond) - started >= min_ms
        assert redirected_to(result, 302) == ~p"/users/log-in"
        assert result.assigns.flash == %{"error" => "Invalid email or password", "email" => email}
        refute get_session(result, :user_token)
      end
    end
  end

  describe "POST /users/log-in - magic link" do
    test "switching accounts disconnects the outgoing browser and opens the new account home", %{
      conn: conn,
      user: first
    } do
      {first_link, _} = generate_user_magic_link_token(first)
      remembered = post(conn, ~p"/users/log-in", %{"user" => %{"token" => first_link, "remember_me" => "true"}})
      second = user_fixture()
      {second_link, _} = generate_user_magic_link_token(second)

      original_topic = get_session(remembered, :live_socket_id)
      @endpoint.subscribe(original_topic)
      other_device = Users.generate_user_session_token(first)

      offset_user_token(get_session(remembered, :user_token), -8, :day)
      renewed = get(recycle(remembered), ~p"/")
      renewed_topic = get_session(renewed, :live_socket_id)
      assert renewed_topic == original_topic
      refute Users.get_user_by_session_token(get_session(remembered, :user_token))
      stale = get(recycle(remembered), ~p"/users/settings")
      assert redirected_to(stale) == ~p"/users/log-in"
      refute Map.has_key?(stale.resp_cookies, "_yap_key")

      result = post(recycle(renewed), ~p"/users/log-in", %{"user" => %{"token" => second_link}})

      assert redirected_to(result) == ~p"/"
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^original_topic}
      assert redirected_to(get(recycle(remembered), ~p"/users/settings")) == ~p"/users/log-in"
      assert redirected_to(get(recycle(renewed), ~p"/users/settings")) == ~p"/users/log-in"
      assert Users.get_user_by_session_token(other_device)

      assert {signed_in, _} = Users.get_user_by_session_token(get_session(result, :user_token))
      assert signed_in.id == second.id
      refute get_session(result, :user_remember_me)
      assert %{max_age: 0} = result.resp_cookies[@remember_me_cookie]
    end

    test "logs the user in", %{conn: conn, user: user} do
      {token, _hashed_token} = generate_user_magic_link_token(user)

      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"token" => token}
        })

      assert get_session(conn, :user_token)
      assert redirected_to(conn) == ~p"/"

      # Now do a logged in request and assert on the menu
      conn = get(conn, ~p"/")
      response = html_response(conn, 200)
      assert response =~ user.email
      assert response =~ ~p"/users/settings"
      assert response =~ ~p"/users/log-out"
    end

    test "confirms unconfirmed user", %{conn: conn, unconfirmed_user: user} do
      {token, _hashed_token} = generate_user_magic_link_token(user)
      refute user.confirmed_at

      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"token" => token},
          "_action" => "confirmed"
        })

      assert get_session(conn, :user_token)
      assert redirected_to(conn) == ~p"/"
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "User confirmed successfully."

      assert Users.get_user!(user.id).confirmed_at

      # Now do a logged in request and assert on the menu
      conn = get(conn, ~p"/")
      response = html_response(conn, 200)
      assert response =~ user.email
      assert response =~ ~p"/users/settings"
      assert response =~ ~p"/users/log-out"
    end

    test "redirects to login page when magic link is invalid", %{conn: conn} do
      for token <- ["invalid", "broken%"] do
        result = post(conn, ~p"/users/log-in", %{"user" => %{"token" => token}})

        assert Phoenix.Flash.get(result.assigns.flash, :error) ==
                 "The link is invalid or it has expired."

        assert redirected_to(result) == ~p"/users/log-in"
      end
    end
  end

  describe "GET /users/settings/confirm-email/:token" do
    setup %{user: user} do
      user = set_password(user)
      email = unique_user_email()

      token =
        extract_user_token(fn url ->
          Users.deliver_user_update_email_instructions(%{user | email: email}, user.email, url)
        end)

      %{user: user, path: ~p"/users/settings/confirm-email/#{token}", email: email}
    end

    test "requires login and confirms the email only once", %{conn: conn, user: user, path: path, email: email} do
      assert redirected_to(get(conn, path)) == ~p"/users/log-in"
      signed_in = log_in_user(conn, user)
      changed = get(signed_in, path)
      assert redirected_to(changed) == ~p"/users/settings"
      assert Phoenix.Flash.get(changed.assigns.flash, :info) == "Email changed successfully."
      assert Users.get_user!(user.id).email == email

      for invalid_path <- [path, ~p"/users/settings/confirm-email/oops"] do
        rejected = get(signed_in, invalid_path)
        assert redirected_to(rejected) == ~p"/users/settings"
        assert Phoenix.Flash.get(rejected.assigns.flash, :error) =~ "invalid or it has expired"
      end
    end

    test "resumes the confirmation after recent authentication expires", %{
      conn: conn,
      user: user,
      path: path,
      email: email
    } do
      browser = log_in_user(conn, user, token_authenticated_at: DateTime.add(DateTime.utc_now(), -11, :minute))
      challenge = get(browser, path)
      assert redirected_to(challenge) == ~p"/users/log-in"
      assert Users.get_user!(user.id).email == user.email

      signed_in =
        post(recycle(challenge), ~p"/users/log-in", %{user: %{email: user.email, password: valid_user_password()}})

      assert redirected_to(signed_in) == path
      refute get_session(signed_in, :user_return_to)
      assert redirected_to(get(recycle(signed_in), path)) == ~p"/users/settings"
      assert Users.get_user!(user.id).email == email
    end
  end

  describe "POST /users/update-password" do
    test "replaces the signed-in user's sessions even if another email is submitted", %{conn: conn, user: user} do
      user = set_password(user)
      other_user = user_fixture() |> set_password()
      other_device = Users.generate_user_session_token(user)
      other_account_session = Users.generate_user_session_token(other_user)
      topic = "users_sessions:#{other_device.id}"
      @endpoint.subscribe(topic)

      conn =
        post(conn, ~p"/users/log-in", %{
          "user" => %{"email" => user.email, "password" => valid_user_password(), "remember_me" => "true"}
        })

      original_token = get_session(conn, :user_token)
      override_token_authenticated_at(original_token, DateTime.add(DateTime.utc_now(), -15, :minute))

      result =
        post(recycle(conn), ~p"/users/update-password", %{
          "user" => %{"email" => other_user.email, "password" => "a new valid password"}
        })

      assert redirected_to(result) == ~p"/users/settings"
      assert {signed_in, _} = Users.get_user_by_session_token(get_session(result, :user_token))
      assert signed_in.id == user.id
      assert Users.sudo_mode?(signed_in, -10)
      assert get_session(result, :user_remember_me)
      assert result.resp_cookies[@remember_me_cookie].max_age > 0
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^topic}
      refute Users.get_user_by_session_token(other_device)
      refute Users.get_user_by_session_token(original_token)
      assert Users.get_user_by_session_token(other_account_session)
    end

    test "an invalid password leaves the current session usable", %{conn: conn, user: user} do
      conn = log_in_user(conn, user)
      original_token = get_session(conn, :user_token)
      result = post(conn, ~p"/users/update-password", %{"user" => %{"password" => "short"}})

      assert redirected_to(result) == ~p"/users/settings"
      assert Phoenix.Flash.get(result.assigns.flash, :error)
      assert get_session(result, :user_token) == original_token
      assert Users.get_user_by_session_token(original_token)
    end
  end

  describe "DELETE /users/log-out" do
    test "logs the user out", %{conn: conn, user: user} do
      other_device = Users.generate_user_session_token(user)
      conn = conn |> log_in_user(user) |> delete(~p"/users/log-out")
      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :user_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Logged out successfully"
      assert Users.get_user_by_session_token(other_device)
    end

    test "logout on day eight revokes the presented cookie and disconnects its socket", %{conn: conn, user: user} do
      {link, _} = generate_user_magic_link_token(user)
      browser = post(conn, ~p"/users/log-in", %{user: %{token: link, remember_me: "true"}})
      token = get_session(browser, :user_token)
      topic = get_session(browser, :live_socket_id)
      @endpoint.subscribe(topic)
      offset_user_token(token, -8, :day)

      # Reopen the browser using only its persistent cookie.
      reopened = browser |> recycle() |> Plug.Test.delete_req_cookie("_yap_key")
      signed_out = delete(reopened, ~p"/users/log-out")
      assert redirected_to(signed_out) == ~p"/"
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^topic}
      refute Users.get_user_by_session_token(token)
      assert redirected_to(get(reopened, ~p"/users/settings")) == ~p"/users/log-in"
    end

    test "logout with the pre-renewal remember-me cookie revokes the rotated credential", %{conn: conn, user: user} do
      {link, _} = generate_user_magic_link_token(user)
      browser = post(conn, ~p"/users/log-in", %{user: %{token: link, remember_me: "true"}})
      original = get_session(browser, :user_token)
      offset_user_token(original, -8, :day)
      renewed = get(recycle(browser), ~p"/users/log-in")
      current = get_session(renewed, :user_token)
      assert current.id == original.id
      assert current.token != original.token
      assert Users.get_user_by_session_token(current)

      stale_browser = browser |> recycle() |> Plug.Test.delete_req_cookie("_yap_key")
      assert redirected_to(delete(stale_browser, ~p"/users/log-out")) == ~p"/"
      refute Users.get_user_by_session_token(current)
    end

    test "succeeds even if the user is not logged in", %{conn: conn} do
      conn = delete(conn, ~p"/users/log-out")
      assert redirected_to(conn) == ~p"/"
      refute get_session(conn, :user_token)
      assert Phoenix.Flash.get(conn.assigns.flash, :info) =~ "Logged out successfully"
    end
  end

  describe "DELETE /users/log-out-all" do
    test "disconnects both devices and rejects their saved credentials", %{conn: conn, user: user} do
      user = set_password(user)
      params = %{"user" => %{"email" => user.email, "password" => valid_user_password(), "remember_me" => "true"}}
      laptop = post(conn, ~p"/users/log-in", params)
      phone = post(conn, ~p"/users/log-in", params)
      laptop_topic = get_session(laptop, :live_socket_id)
      phone_topic = get_session(phone, :live_socket_id)
      @endpoint.subscribe(laptop_topic)
      @endpoint.subscribe(phone_topic)
      other_account = user_fixture()
      other_token = Users.generate_user_session_token(other_account)

      result = delete(recycle(laptop), ~p"/users/log-out-all", %{"user_id" => other_account.id})

      assert redirected_to(result) == ~p"/"
      assert Phoenix.Flash.get(result.assigns.flash, :info) == "Logged out of all devices."
      refute get_session(result, :user_token)
      assert %{max_age: 0} = result.resp_cookies[@remember_me_cookie]
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^laptop_topic}
      assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^phone_topic}
      refute Users.get_user_by_session_token(get_session(laptop, :user_token))
      assert redirected_to(get(recycle(phone), ~p"/users/settings")) == ~p"/users/log-in"

      remembered = put_req_cookie(conn, @remember_me_cookie, phone.resp_cookies[@remember_me_cookie].value)
      assert redirected_to(get(remembered, ~p"/users/settings")) == ~p"/users/log-in"
      assert Users.get_user_by_session_token(other_token)
    end

    test "requires authentication", %{conn: conn} do
      assert redirected_to(delete(conn, ~p"/users/log-out-all")) == ~p"/users/log-in"
    end

    test "rejects logout without a CSRF token", %{conn: conn, user: user} do
      conn = conn |> log_in_user(user) |> put_private(:plug_skip_csrf_protection, false)

      assert_raise Plug.CSRFProtection.InvalidCSRFTokenError, fn ->
        delete(conn, ~p"/users/log-out-all")
      end

      assert Users.get_user_by_session_token(get_session(conn, :user_token))
    end

    test "requests reauthentication when settings have been open too long", %{conn: conn, user: user} do
      conn = log_in_user(conn, user, token_authenticated_at: DateTime.add(DateTime.utc_now(), -21, :minute))
      token = get_session(conn, :user_token)
      result = delete(conn, ~p"/users/log-out-all")

      assert redirected_to(result) == ~p"/users/log-in"
      assert Phoenix.Flash.get(result.assigns.flash, :error) =~ "re-authenticate"
      assert Users.get_user_by_session_token(token)
    end
  end
end
