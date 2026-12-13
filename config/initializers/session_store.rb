# Keep members signed in across browser restarts so short-lived, single-use
# magic links don't force frequent re-sign-ins. Refreshed daily on visit in
# MemberAuthentication#set_current_member. (Admin auth uses its own DB-backed
# Session cookie in Authentication, independent of this store.)
Rails.application.config.session_store :cookie_store,
  key: "_roe_session",
  expire_after: 60.days,
  same_site: :lax
