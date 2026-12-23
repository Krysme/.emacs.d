;;; init-hermes.el --- Native Hermes chats -*- lexical-binding: t; -*-

(use-package hermes
  :straight (hermes :type git :host github :repo "yurii-tov/emacs-hermes"
                    :files ("lisp/*.el"))
  :commands (hermes-chat hermes-switch-to-chat))

(defun my/hermes (&optional directory)
  "Start Hermes in DIRECTORY, or switch chats from an existing chat."
  (interactive)
  (if (and (not directory) (derived-mode-p 'hermes-chat-mode))
      (call-interactively #'hermes-switch-to-chat)
    (let ((default-directory
           (file-name-as-directory
            (expand-file-name
             (or directory (read-directory-name "Hermes directory: " nil nil t))))))
      (hermes-chat))))

(defun my/hermes-history-tool (original message)
  "Keep the displayable tool result when restoring a chat."
  (let ((entry (funcall original message)))
    (when (eq (plist-get entry :role) 'tool)
      (let ((text (plist-get (hermes-transport-history-projection message) :content)))
        (unless (equal text (hermes-transport--get message 'context))
          (setq entry (plist-put entry :my-result text)))))
    entry))

(defun my/hermes-tool-disclosure (original entry content blocks)
  "Let Hermes fold tool results even when the command fits on one line."
  (let* ((event (plist-get (plist-get entry :metadata) :event))
         (result (or (hermes-transport--non-blank-string (plist-get event :result-text))
                     (plist-get event :result) (plist-get entry :my-result))))
    (if (and (eq (plist-get entry :role) 'tool) (not blocks)
             (not (plist-get event :prompt-request-p))
             result (not (equal result "")))
        (list (hermes-chat--first-line content)
              (lambda ()
                (let ((body (if (stringp result) result
                              (condition-case nil
                                  (json-serialize result)
                                (error (prin1-to-string result))))))
                  (concat (unless (equal content (hermes-chat--first-line content))
                            (concat content "\n"))
                          (hermes-chat--sanitize-content body))))
              nil)
      (funcall original entry content blocks))))

(defun my/hermes-tab ()
  "Toggle details on the current line, otherwise use Hermes completion/navigation."
  (interactive)
  (let ((toggle (and (< (point) hermes-chat--input-marker)
                     (text-property-any (line-beginning-position) (line-end-position)
                                        'action #'hermes-chat--toggle-entry-button))))
    (cond (toggle (save-excursion (button-activate (button-at toggle))))
          ((and (< (point) hermes-chat--input-marker)
                (when-let* ((node (hermes-chat--entry-node-at (point))))
                  (and (eq (plist-get (ewoc-data node) :role) 'tool)
                       (= (line-beginning-position) (ewoc-location node)))))
           (message "No expandable tool output on this row"))
          (t (hermes-chat-tab)))))

(with-eval-after-load 'hermes-chat
  (advice-add 'hermes-chat--history-entry :around #'my/hermes-history-tool)
  (advice-add 'hermes-chat--transient-disclosure :around #'my/hermes-tool-disclosure)
  ;; Text buttons bind TAB to forward-button ahead of Evil's maps.
  (define-key hermes-chat-mode-map [remap forward-button] #'my/hermes-tab)
  (define-key hermes-chat-mode-map (kbd "C-c RET") #'hermes-chat-send)
  (define-key hermes-chat-mode-map (kbd "C-<return>") #'hermes-chat-send)
  (with-eval-after-load 'evil
    (evil-define-key '(normal motion insert) hermes-chat-mode-map
      (kbd "TAB") #'my/hermes-tab
      (kbd "<tab>") #'my/hermes-tab)
    (evil-define-key 'insert hermes-chat-mode-map
      (kbd "RET") #'newline
      (kbd "C-c RET") #'hermes-chat-send
      (kbd "C-<return>") #'hermes-chat-send)))

;; Hermes 1.0.6 rejects the native client's optional Emacs source tag.
(defun my/hermes-compat-source (args)
  "Omit the Emacs source tag on session creation and resumption."
  (when (and (member (nth 1 args) '("session.create" "session.resume"))
             (equal (alist-get 'source (nth 2 args)) "emacs"))
    (setf (nth 2 args) (seq-remove (lambda (pair) (eq (car pair) 'source))
                                   (nth 2 args))))
  args)

(with-eval-after-load 'hermes-dashboard-transport
  (advice-add 'hermes-dashboard-transport-request :filter-args
              #'my/hermes-compat-source))

(defun my/hermes-context ()
  "Append the selection or current line to a Hermes draft without sending."
  (interactive)
  (when (derived-mode-p 'hermes-chat-mode)
    (user-error "Run this from the source buffer"))
  (require 'hermes-chat)
  (let* ((selected (use-region-p))
         (beg (if selected (region-beginning) (line-beginning-position)))
         (end (if selected (region-end) (line-end-position)))
         (first (line-number-at-pos beg t))
         (last (line-number-at-pos (max beg (1- end)) t))
         (text (string-remove-suffix "\n" (buffer-substring-no-properties beg end)))
         (file buffer-file-name)
         (name (buffer-name))
         (lang (pcase (and file (file-name-extension file))
                 ("rs" "rust") ("el" "elisp") ("py" "python")
                 ((or "cpp" "cc" "hpp") "cpp")
                 (_ (string-remove-suffix "-ts" (string-remove-suffix "-mode" (symbol-name major-mode))))))
         (fence "```")
         (chats (hermes-chat--live-buffers)))
    (while (string-search fence text) (setq fence (concat fence "`")))
    (cond ((null chats) (hermes-chat))
          ((null (cdr chats)) (hermes-switch-to-chat (car chats)))
          (t (call-interactively #'hermes-switch-to-chat)))
    (unless (derived-mode-p 'hermes-chat-mode) (user-error "No Hermes draft"))
    (widen)
    (goto-char (point-max))
    (let ((draft (hermes-chat-input-string)))
      (insert (cond ((or (string-empty-p draft) (string-suffix-p "\n\n" draft)) "")
                    ((string-suffix-p "\n" draft) "\n") (t "\n\n"))
              (format "`%s:%d%s`\n%s%s\n%s\n%s\n\n"
                      (if file (file-relative-name file default-directory) name)
                      first (if (= first last) "" (format "-%d" last))
                      fence lang text fence)))
    (when (bound-and-true-p evil-local-mode) (evil-insert-state))))

(provide 'init-hermes)