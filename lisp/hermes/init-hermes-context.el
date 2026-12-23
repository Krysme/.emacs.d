;;; init-hermes-context.el --- Hermes context -*- lexical-binding: t; -*-

(defun my/hermes-language ()
       (pcase (and buffer-file-name (file-name-extension buffer-file-name))
              ("rs" "rust") ("el" "elisp") ("py" "python")
              ((or "cpp" "cc" "hpp") "cpp")
              (_ (string-remove-suffix "-ts" (string-remove-suffix "-mode" (symbol-name major-mode))))))

(defun my/hermes-code-block (text)
       (let ((fence "```"))
            (while (string-search fence text) (setq fence (concat fence "`")))
            (format "%s%s\n%s\n%s\n\n" fence (my/hermes-language) text fence)))

(defun my/hermes-source-snippet (beg end)
       "Capture the line range and unsaved source before switching to chat."
       (let* ((first (line-number-at-pos beg t))
              (last (line-number-at-pos (max beg (1- end)) t))
              (text (buffer-substring-no-properties beg end))
              (range (if (= first last) (number-to-string first) (format "%d-%d" first last))))
             (cons range (my/hermes-code-block (string-remove-suffix "\n" text)))))

(defun my/hermes-select-draft ()
       (pcase (hermes-chat--live-buffers)
              ('nil (hermes-chat))
              (`(,chat) (hermes-switch-to-chat chat))
              (_ (call-interactively #'hermes-switch-to-chat)))
       (unless (derived-mode-p 'hermes-chat-mode) (user-error "No Hermes draft")))

(defun my/hermes-draft-separator (draft)
       (cond ((or (string-empty-p draft) (string-suffix-p "\n\n" draft)) "")
             ((string-suffix-p "\n" draft) "\n")
             (t "\n\n")))

(defun my/hermes-append-source (file name snippet)
       "Resolve FILE relative to the destination chat, not the source buffer."
       (widen)
       (goto-char (point-max))
       (insert (my/hermes-draft-separator (hermes-chat-input-string))
               (format "`%s:%s`\n%s" (if file (file-relative-name file default-directory) name)
                       (car snippet) (cdr snippet)))
       (when (bound-and-true-p evil-local-mode) (evil-insert-state)))

(defun my/hermes-context ()
       "Append the selection or current line to a Hermes draft without sending."
       (interactive)
       (when (derived-mode-p 'hermes-chat-mode) (user-error "Run this from the source buffer"))
       (require 'hermes-chat)
       (let ((file buffer-file-name) (name (buffer-name))
             (snippet (if (use-region-p)
                              (my/hermes-source-snippet (region-beginning) (region-end))
                              (my/hermes-source-snippet (line-beginning-position) (line-end-position)))))
            (my/hermes-select-draft)
            (my/hermes-append-source file name snippet)))

(provide 'init-hermes-context)
