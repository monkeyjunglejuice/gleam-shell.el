;;; gsh-eglot-tests.el --- Eglot backend tests -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'gleam-shell-eglot)

(ert-deftest gsh-eglot-utf16-positions ()
  (let ((text "a😀\nb😀c"))
    (should (equal (gsh-eglot--position text 5)
                   '(:line 1 :character 3)))
    (should (= (gsh-eglot--offset text '(:line 1 :character 3)) 5))
    (should-not (gsh-eglot--offset text '(:line 0 :character 2)))
    (should-not (gsh-eglot--offset text '(:line 4 :character 0)))))

(ert-deftest gsh-eglot-projection ()
  (let ((projection (gsh-eglot--projection "import gleam/list" "list.ma")))
    (should (equal (substring (car projection) (cdr projection))
                   "list.ma\n}\n"))
    (should (string-match-p "pub fn gsh_emacs_completion()" (car projection))))
  (dolist (input '("import gleam/list" "pub fn foo() { 1 }"
                   "type T { T }" "const x = 1"))
    (let ((projection (gsh-eglot--projection "" input)))
        (should (equal (car projection) (concat "\n" input "\n"))))))

(ert-deftest gsh-eglot-plain-candidates ()
  (should (equal (gsh-eglot--candidate '(:label "map") "list.ma"
                                     0 7 "list.ma")
                 "list.map"))
  (should (equal (gsh-eglot--candidate
                  '(:label "map(f)" :insertText "map(${1:f})"
                    :insertTextFormat 2)
                  "list.ma" 0 7 "list.ma")
                 "list.map"))
  (should (equal (gsh-eglot--candidate '(:label "list.map") "list.ma"
                                     0 7 "list.ma")
                 "list.map")))

(ert-deftest gsh-eglot-bounded-edits ()
  (let* ((text "😀 list.ma")
         (range '(:start (:line 0 :character 8)
                  :end (:line 0 :character 10)))
         (item (list :label "map" :textEdit
                     (list :range range :newText "map"))))
    (should (equal (gsh-eglot--candidate item text 2 9 "list.ma")
                   "list.map"))
    (should (equal
             (gsh-eglot--candidate
              (list :label "map" :textEdit
                    (list :insert range :replace range :newText "map"))
              text 2 9 "list.ma")
             "list.map"))
    (should-not (gsh-eglot--candidate item text 3 8 "ist.m"))))

(ert-deftest gsh-eglot-document-lifecycle ()
  (let ((source (generate-new-buffer " *gsh-eglot-source*"))
        (root (make-temp-file "gsh-eglot-" t))
        notifications response fail)
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name "gleam.toml" root)
            (insert "name = \"test\""))
          (with-current-buffer source
            (setq default-directory (file-name-as-directory root))
            (insert "import gleam/list\n// 😀"))
          (with-temp-buffer
            (setq gsh-eglot-source-buffer source)
            (insert "old transcript\nlist.ma")
            (let ((input-start 16))
              (cl-letf (((symbol-function 'gsh--input-start)
                         (lambda () input-start))
                        ((symbol-function 'gsh--completion-bounds)
                         (lambda () (cons input-start (point))))
                        ((symbol-function 'eglot-current-server)
                         (lambda () 'server))
                        ((symbol-function 'jsonrpc-notify)
                         (lambda (_server method params)
                           (push (cons method params) notifications)))
                        ((symbol-function 'jsonrpc-request)
                         (lambda (_server _method _params)
                           (if fail (error "Server failure") response))))
                (setq response '(:items [(:label "map" :detail "List(a)")]))
                (let ((capf (gsh-eglot-completion-at-point)))
                  (should (equal (seq-take capf 3)
                                 (list input-start (point) '("list.map"))))
                  (should (equal
                           (funcall (plist-get (nthcdr 3 capf)
                                               :annotation-function)
                                    "list.map")
                           " List(a)")))
                (should (eq (caar notifications) :textDocument/didOpen))
                (should-not (string-match-p
                             "old transcript"
                             (plist-get gsh-eglot--document :text)))
                (should (equal (with-current-buffer source (buffer-string))
                               "import gleam/list\n// 😀"))
                (let ((path (plist-get gsh-eglot--document :path)))
                  (should (file-exists-p path))
                  (should (string-prefix-p (expand-file-name "test/" root)
                                           path)))
                (gsh-eglot-completion-at-point)
                (should (= (length notifications) 1))
                (insert "p")
                (setq response [(:label "map")])
                (gsh-eglot-completion-at-point)
                (should (eq (caar notifications) :textDocument/didChange))
                (should (= (plist-get gsh-eglot--document :version) 1))
                (setq fail t)
                (let ((path (plist-get gsh-eglot--document :path)))
                  (should-error (gsh-eglot-completion-at-point))
                  (should-not (file-exists-p path)))
                (should-not gsh-eglot--document)
                (should-not (file-directory-p (expand-file-name "test/" root)))
                (should (eq (caar notifications) :textDocument/didClose))
                (setq fail nil)
                (gsh-eglot-completion-at-point)
                (kill-buffer source)
                (should-not gsh-eglot--document)
                (should (eq (caar notifications) :textDocument/didClose))))))
      (when (buffer-live-p source) (kill-buffer source))
      (delete-directory root t))))

(ert-deftest gsh-eglot-no-server ()
  (with-temp-buffer
    (cl-letf (((symbol-function 'gsh--input-start) (lambda () 1))
              ((symbol-function 'gsh--completion-bounds)
               (lambda () (cons 1 1))))
      (should-not (gsh-eglot-completion-at-point)))))

(provide 'gsh-eglot-tests)
;;; gsh-eglot-tests.el ends here
