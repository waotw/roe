require "test_helper"
require "tmpdir"

# A folder goes up in batches (Rack takes 128 files per request), then opens
# the same review as a ZIP.
class Admin::FileImportsFolderTest < ActionDispatch::IntegrationTest
  setup { sign_in_as(User.take) }

  def upload(dir, name, content)
    path = File.join(dir, name.tr("/", "_"))
    File.write(path, content)
    Rack::Test::UploadedFile.new(path, "text/plain")
  end

  def token_dir(token) = Admin::FileImportsController::IMPORTS_ROOT.join(token)

  test "batches land in one upload, then the review opens" do
    Dir.mktmpdir do |dir|
      post folder_files_admin_file_imports_path, params: {
        files: [ upload(dir, "a", "---\ntitle: Hello\n---\nHi"), upload(dir, "b", "<p>x</p>") ],
        paths: [ "My Site/_posts/2024-01-05-hello.md", "My Site/img/x.html" ]
      }
      assert_response :success
      token = response.parsed_body["token"]
      assert_match Admin::FileImportsController::TOKEN_RE, token

      post folder_files_admin_file_imports_path, params: {
        token: token, files: [ upload(dir, "c", "# About\n\nUs") ], paths: [ "My Site/about.md" ]
      }
      assert_response :success
      assert_equal token, response.parsed_body["token"]
      assert File.file?(token_dir(token).join("My Site/_posts/2024-01-05-hello.md"))
      assert File.file?(token_dir(token).join("My Site/about.md"))

      get review_admin_file_imports_path(token: token)
      assert_response :success
      assert_select "input[name=token][value=?]", token
      assert_select "[data-test=review-group]"
    ensure
      FileUtils.rm_rf(token_dir(token)) if token
    end
  end

  test "a path that leaves the upload is refused, and nothing is kept" do
    before = Dir.children(Admin::FileImportsController::IMPORTS_ROOT.to_s) rescue []
    Dir.mktmpdir do |dir|
      post folder_files_admin_file_imports_path, params: { files: [ upload(dir, "a", "x") ], paths: [ "../../escape.md" ] }

      assert_response :unprocessable_entity
      assert_not File.exist?(Admin::FileImportsController::IMPORTS_ROOT.join("../escape.md"))
      assert_equal before.sort, (Dir.children(Admin::FileImportsController::IMPORTS_ROOT.to_s) rescue []).sort
    end
  end

  test "an expired or made-up token is refused" do
    made_up = "f" * 16
    Dir.mktmpdir do |dir|
      post folder_files_admin_file_imports_path, params: { token: made_up, files: [ upload(dir, "a", "x") ], paths: [ "a.md" ] }
      assert_response :not_found
    end

    get review_admin_file_imports_path(token: made_up)
    assert_redirected_to admin_file_imports_path
  end

  test "an upload left for over a day is cleared when the next one starts" do
    old = token_dir("aaaaaaaaaaaaaaaa")
    FileUtils.mkdir_p(old)
    FileUtils.touch(old, mtime: 2.days.ago.to_time)

    Dir.mktmpdir do |dir|
      post folder_files_admin_file_imports_path, params: { files: [ upload(dir, "a", "# A\n\nx") ], paths: [ "a.md" ] }
      FileUtils.rm_rf(token_dir(response.parsed_body["token"]))
    end

    assert_not Dir.exist?(old)
  ensure
    FileUtils.rm_rf(old)
  end

  test "an empty batch or directory path is refused and leaves nothing behind" do
    before = Dir.children(Admin::FileImportsController::IMPORTS_ROOT.to_s) rescue []
    post folder_files_admin_file_imports_path, params: { files: [], paths: [] }
    assert_response :unprocessable_entity

    Dir.mktmpdir do |dir|
      post folder_files_admin_file_imports_path, params: { files: [ upload(dir, "a", "x") ], paths: [ "sub/" ] }
      assert_response :unprocessable_entity
    end
    assert_equal before.sort, (Dir.children(Admin::FileImportsController::IMPORTS_ROOT.to_s) rescue []).sort
  end

  test "the index offers a folder" do
    get admin_file_imports_path

    assert_select "[data-test=folder-upload] input[type=file][webkitdirectory]"
  end
end
