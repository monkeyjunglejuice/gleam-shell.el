;;; gleam-shell-eglot.el --- Eglot for gsh -*- lexical-binding: t; -*-

;; Copyright (C) 2026
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Complete live shell input using an existing Gleam Eglot connection.
;; A valid temporary test module makes the shell document visible to Gleam LSP.

;;; Code:

(require 'cl-lib)
(require 'eglot)
(require 'jsonrpc)
(require 'subr-x)

(declare-function gsh--completion-bounds "gleam-shell" ())
(declare-function gsh--input-start "gleam-shell" ())

(defvar-local gsh-eglot-source-buffer nil
  "Gleam buffer providing the shell's Eglot server and source context.")

(defvar-local gsh-eglot--document nil
  "Current virtual document state, or nil.")

(defun gsh-eglot--root (&optional buffer)
  "Return the Gleam project directory for BUFFER, or nil."
  (with-current-buffer (or buffer (current-buffer))
    (when-let* ((root (locate-dominating-file default-directory "gleam.toml")))
      (file-name-as-directory (file-truename root)))))

(defun gsh-eglot--source-p (buffer root)
  "Return non-nil if BUFFER is a managed Gleam buffer in ROOT."
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (and (or (derived-mode-p 'gleam-mode)
                  (and buffer-file-name
                       (string-suffix-p ".gleam" buffer-file-name)))
              (eglot-managed-p)
              (eglot-current-server)
              (equal root (gsh-eglot--root))))))

;;;###autoload
(defun gsh-eglot-set-source-buffer (buffer)
  "Select BUFFER as this shell's managed Gleam source context.
Interactively, choose an Eglot-managed Gleam buffer in this project."
  (interactive
   (let* ((root (gsh-eglot--root))
          (buffers (cl-remove-if-not
                    (lambda (buffer) (gsh-eglot--source-p buffer root))
                    (buffer-list)))
          (default (cond ((memq (current-buffer) buffers) (current-buffer))
                         ((memq gsh-eglot-source-buffer buffers)
                          gsh-eglot-source-buffer)
                         (t (car buffers)))))
     (unless (and root buffers)
       (user-error "No Eglot-managed Gleam buffer in this project"))
     (list (get-buffer
            (completing-read "Gleam source buffer: "
                             (mapcar #'buffer-name buffers) nil t nil nil
                             (buffer-name default))))))
  (unless (and (gsh-eglot--root)
               (gsh-eglot--source-p buffer (gsh-eglot--root)))
    (user-error "Select a managed Gleam buffer in this project"))
  (gsh-eglot-cleanup)
  (setq gsh-eglot-source-buffer buffer))

(defun gsh-eglot-cleanup ()
  "Close this shell's Eglot document and delete its temporary module.
Call when restarting the shell or changing its source context."
  (when-let* ((document gsh-eglot--document))
    (setq gsh-eglot--document nil)
    (when (buffer-live-p (plist-get document :source))
      (with-current-buffer (plist-get document :source)
        (remove-hook 'kill-buffer-hook (plist-get document :kill-hook) t)))
    (unwind-protect
        (condition-case nil
            (jsonrpc-notify (plist-get document :server)
                            :textDocument/didClose
                            (list :textDocument
                                  (list :uri (plist-get document :uri))))
          (error nil))
      (delete-file (plist-get document :path))
      (when-let* ((directory (plist-get document :created-directory))
                ((null (directory-files
                        directory nil directory-files-no-dot-files-regexp))))
        (delete-directory directory)))))

(defun gsh-eglot--position (text offset)
  "Return the UTF-16 LSP position at character OFFSET in TEXT."
  (let* ((prefix (substring text 0 offset))
         (line (cl-count ?\n prefix))
         (start (or (cl-position ?\n prefix :from-end t) -1))
         (column (cl-loop for char across (substring prefix (1+ start))
                          sum (if (> char #xffff) 2 1))))
    (list :line line :character column)))

(defun gsh-eglot--offset (text position)
  "Return the character offset of UTF-16 POSITION in TEXT, or nil."
  (let ((line (plist-get position :line))
        (column (plist-get position :character))
        (offset 0))
    (when (and (natnump line) (natnump column))
      (catch 'invalid
        (dotimes (_ line)
          (let ((newline (string-match "\n" text offset)))
            (unless newline (throw 'invalid nil))
            (setq offset (1+ newline))))
        (while (> column 0)
          (when (or (= offset (length text))
                    (= (aref text offset) ?\n))
            (throw 'invalid nil))
          (cl-decf column (if (> (aref text offset) #xffff) 2 1))
          (cl-incf offset))
        (and (zerop column) offset)))))

(defun gsh-eglot--projection (source input)
  "Return (TEXT . INPUT-OFFSET) using SOURCE and live INPUT."
  (let* ((top-level
          (string-match-p
           (concat "\\`[[:space:]]*\\(?:pub[[:space:]]+\\)?"
                   "\\(?:import\\|fn\\|type\\|const\\)\\_>")
           input))
         (prefix (concat source "\n"
                         (unless top-level
                           "pub fn gsh_emacs_completion() {\n"))))
    (cons (concat prefix input (if top-level "\n" "\n}\n"))
          (length prefix))))

(defun gsh-eglot--sync (source server text)
  "Synchronize the virtual document for SOURCE and SERVER with TEXT."
  (unless (and (eq server (plist-get gsh-eglot--document :server))
               (eq source (plist-get gsh-eglot--document :source)))
    (gsh-eglot-cleanup))
  (if gsh-eglot--document
      (unless (equal text (plist-get gsh-eglot--document :text))
        (let ((version (1+ (plist-get gsh-eglot--document :version))))
          (jsonrpc-notify
           server :textDocument/didChange
           (list :textDocument
                 (list :uri (plist-get gsh-eglot--document :uri)
                       :version version)
                 :contentChanges (vector (list :text text))))
          (setq gsh-eglot--document
                (plist-put gsh-eglot--document :version version))
          (setq gsh-eglot--document
                (plist-put gsh-eglot--document :text text))))
    (let* ((shell (current-buffer))
           (directory (expand-file-name "test/" (gsh-eglot--root source)))
           (created-directory (unless (file-directory-p directory) directory))
           (path (expand-file-name
                  (concat "gsh_emacs_"
                          (substring (md5 (format "%s:%s:%s" shell
                                                  (float-time) (random)))
                                     0 16)
                          ".gleam")
                  directory))
           (uri (eglot-path-to-uri path))
           (kill-hook (lambda ()
                        (when (buffer-live-p shell)
                          (with-current-buffer shell
                            (gsh-eglot-cleanup))))))
      ;; Gleam discovers modules on disk, then reads their open-document text.
      ;; Keep a valid stub on disk so concurrent builds never see shell input.
      (when created-directory (make-directory directory))
      (write-region "pub fn gsh_emacs_completion() { Nil }\n"
                    nil path nil 'silent nil 'excl)
      (setq gsh-eglot--document
            (list :server server :source source :uri uri :version 0
                  :path path :created-directory created-directory
                  :text text :kill-hook kill-hook))
      (add-hook 'kill-buffer-hook #'gsh-eglot-cleanup nil t)
      (with-current-buffer source
        (add-hook 'kill-buffer-hook kill-hook nil t))
      (jsonrpc-notify server :textDocument/didOpen
                      (list :textDocument
                            (list :uri uri :languageId "gleam"
                                  :version 0 :text text)))))
  (plist-get gsh-eglot--document :uri))

(defun gsh-eglot--plain-label (label)
  "Return a plain Gleam symbol from LABEL, or nil."
  (when (and (stringp label)
             (string-match
              "\\`[[:alpha:]_][[:alnum:]_./]*\\(?:\\'\\|[ (:]\\)" label))
    (string-trim-right (match-string 0 label) "[ (:]+")))

(defun gsh-eglot--candidate (item text start end token)
  "Convert ITEM to a plain replacement for TOKEN in TEXT at START..END."
  (let* ((edit (plist-get item :textEdit))
         (range (and edit (or (plist-get edit :replace)
                             (plist-get edit :range))))
         (snippet (= (or (plist-get item :insertTextFormat) 1) 2))
         (value (if snippet
                    (gsh-eglot--plain-label (plist-get item :label))
                  (or (plist-get edit :newText)
                      (plist-get item :insertText)
                      (gsh-eglot--plain-label (plist-get item :label))))))
    (when (and (stringp value)
               (string-match-p
                "\\`[[:alpha:]_][[:alnum:]_./]*\\'" value))
      (if edit
          (let ((from (gsh-eglot--offset text (plist-get range :start)))
                (to (gsh-eglot--offset text (plist-get range :end))))
            (when (and from to (<= start from to end)
                       (or (not (plist-get edit :insert))
                           (let* ((insert (plist-get edit :insert))
                                  (a (gsh-eglot--offset
                                      text (plist-get insert :start)))
                                  (b (gsh-eglot--offset
                                      text (plist-get insert :end))))
                             (and a b (<= start a b end)))))
              (concat (substring token 0 (- from start)) value
                      (substring token (- to start)))))
        (let ((prefix (when (string-match "\\`.*[./]" token)
                        (match-string 0 token))))
          (if (and prefix (not (string-prefix-p prefix value)))
              (concat prefix value)
            value))))))

(defun gsh-eglot-completion-at-point ()
  "Complete live gsh input using its source buffer's existing Eglot server.
Return a standard CAPF with plain strings, or nil without a server.
Protocol errors close the virtual document and propagate to the caller."
  (let* ((source gsh-eglot-source-buffer)
         (server (and (buffer-live-p source)
                      (with-current-buffer source (eglot-current-server))))
         (input-start (gsh--input-start))
         (bounds (and input-start (gsh--completion-bounds))))
    (if (not (and server bounds))
        (progn (gsh-eglot-cleanup) nil)
      (condition-case err
          (let* ((start (car bounds))
                 (end (cdr bounds))
                 (input (buffer-substring-no-properties input-start
                                                        (point-max)))
                 (projection
                  (gsh-eglot--projection
                   (with-current-buffer source
                     (save-restriction
                       (widen)
                       (buffer-substring-no-properties (point-min)
                                                       (point-max))))
                   input))
                 (text (car projection))
                 (offset (cdr projection))
                 (uri (gsh-eglot--sync source server text))
                 (response
                  (jsonrpc-request
                   server :textDocument/completion
                   (list :textDocument (list :uri uri)
                         :position
                         (gsh-eglot--position
                          text (+ offset (- (point) input-start))))))
                 (items (if (and (listp response)
                                 (plist-member response :items))
                            (plist-get response :items)
                          response))
                 (token (buffer-substring-no-properties start end))
                 (details (make-hash-table :test #'equal))
                 (candidates
                  (delq nil
                        (mapcar
                         (lambda (item)
                           (when-let* ((candidate
                                        (gsh-eglot--candidate
                                         item text
                                         (+ offset (- start input-start))
                                         (+ offset (- end input-start)) token)))
                             (puthash candidate (plist-get item :detail)
                                      details)
                             candidate))
                         (append items nil)))))
            (when candidates
              (list start end (delete-dups candidates)
                    :exclusive 'no
                    :annotation-function
                    (lambda (candidate)
                      (when-let* ((detail (gethash candidate details)))
                        (concat " " detail))))))
        (error
         (gsh-eglot-cleanup)
         (signal (car err) (cdr err)))))))

(provide 'gleam-shell-eglot)
;;; gleam-shell-eglot.el ends here
