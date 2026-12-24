;;; init-hermes.el --- Native Hermes chats -*- lexical-binding: t; -*-

(use-package hermes
        :straight (hermes :type git :host github :repo "yurii-tov/emacs-hermes"
                          :files ("lisp/*.el"))
        :commands (hermes-chat hermes-switch-to-chat hermes-chat-resume-session))

;; Opening a chat directly can bypass hermes.el and its session picker.
(autoload 'hermes-sessions--read-resume-choice "hermes-sessions")
(with-eval-after-load 'hermes-chat
        (unless hermes-chat--read-session-choice-function
                (setq hermes-chat--read-session-choice-function
                      #'hermes-sessions--read-resume-choice)))

(defun my/hermes (&optional directory)
       "Start Hermes in DIRECTORY, or switch chats from an existing chat."
       (interactive)
       (if (and (not directory) (derived-mode-p 'hermes-chat-mode))
               (call-interactively #'hermes-switch-to-chat)
               (let* ((dir (or directory (read-directory-name "Hermes directory: " nil nil t)))
                      (default-directory (file-name-as-directory (expand-file-name dir))))
                     (hermes-chat))))

(let* ((dir (file-name-directory (or load-file-name buffer-file-name)))
       (load-path (cons (expand-file-name "hermes" dir) load-path)))
     (require 'init-hermes-context)
     (require 'init-hermes-tools)
     (require 'init-hermes-transcript))

(defun my/hermes-restrict-company ()
       "Keep company to Hermes syntax in chat buffers."
       (setq-local company-backends '(company-capf)))

(with-eval-after-load 'hermes-chat
        ;; Only Hermes syntax completes while typing; English stays plain.
        (add-hook 'hermes-chat-mode-hook #'my/hermes-restrict-company)
        (advice-add 'hermes-chat--toggle-entry-expanded :before #'my/hermes-reset-output)
        (advice-add 'hermes-chat--render-history :around #'my/hermes-with-history-calls)
        (advice-add 'hermes-chat--repaint-history :around #'my/hermes-with-history-calls)
        (advice-add 'hermes-chat--insert-detail-body :around #'my/hermes-insert-detail)
        (advice-add 'hermes-chat--history-entry :around #'my/hermes-history-tool)
        (advice-add 'hermes-chat--insert-transient-content :around #'my/hermes-insert-transient)
        ;; Text buttons bind TAB to forward-button ahead of Evil's maps.
        (define-key hermes-chat-mode-map [remap forward-button] #'my/hermes-tab)
        (define-key hermes-chat-mode-map [remap backward-button] #'my/hermes-collapse-all)
        (define-key hermes-chat-mode-map (kbd "C-c RET") #'hermes-chat-send)
        (define-key hermes-chat-mode-map (kbd "C-<return>") #'hermes-chat-send)
        (with-eval-after-load 'evil
                (evil-define-key '(normal motion insert) hermes-chat-mode-map
                        (kbd "TAB") #'my/hermes-tab
                        (kbd "<tab>") #'my/hermes-tab)
                (evil-define-key '(normal motion) hermes-chat-mode-map
                        (kbd "<backtab>") #'my/hermes-collapse-all
                        (kbd "S-TAB") #'my/hermes-collapse-all
                        (kbd "]t") #'my/hermes-next-tool
                        (kbd "[t") #'my/hermes-previous-tool
                        (kbd "]u") #'hermes-chat-next-turn
                        (kbd "[u") #'hermes-chat-previous-turn
                        (kbd "RET") #'my/hermes-return)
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

(provide 'init-hermes)