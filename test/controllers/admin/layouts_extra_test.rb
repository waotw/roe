require "test_helper"
require "tmpdir"

class Admin::LayoutsExtraTest < ActionDispatch::IntegrationTest
  setup { sign_in_as(User.take) }

  test "extra layout files appear in Layouts as inactive and can be edited and deleted" do
    Dir.mktmpdir do |dir|
      LayoutFiles.stubs(:dir).returns(dir)
      File.write(File.join(dir, "header.md"), "[Active](/)\n")
      File.write(File.join(dir, "header.imported.md"), "[Old Home](/)\n")
      File.write(File.join(dir, "footer.replaced.md"), "Old footer\n")

      get admin_layouts_path
      assert_response :success
      assert_select "[data-test=extra-layout]", 2
      assert_select "[data-test=extra-layout]", text: /header\.imported\.md/
      assert_select "[data-test=extra-layout]", text: /inactive/
      assert_select "#delete-modal-layout"

      get admin_edit_extra_layout_path(filename: "header.imported.md")
      assert_response :success
      assert_select "textarea[name=content]", text: /\[Old Home\]\(\/\)/

      patch admin_extra_layout_path(filename: "header.imported.md"), params: { content: "[Edited](/)\n" }
      assert_redirected_to admin_edit_extra_layout_path(filename: "header.imported.md")
      assert_equal "[Edited](/)\n", File.read(File.join(dir, "header.imported.md"))

      delete admin_destroy_extra_layout_path(filename: "header.imported.md")
      assert_redirected_to admin_layouts_path
      assert_not File.exist?(File.join(dir, "header.imported.md"))
      assert File.exist?(File.join(dir, "header.md")), "active header is untouched"
    end
  end

  test "extra layout actions refuse active filenames and traversal paths" do
    Dir.mktmpdir do |dir|
      LayoutFiles.stubs(:dir).returns(dir)
      File.write(File.join(dir, "header.md"), "[Active](/)\n")

      delete admin_destroy_extra_layout_path(filename: "header.md")
      assert_redirected_to admin_layouts_path
      assert File.exist?(File.join(dir, "header.md"))

      assert_nil LayoutFiles.extra_path("../header.md")
      assert_nil LayoutFiles.extra_path("header.md")
    end
  end
end
