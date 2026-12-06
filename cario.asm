; MARIO.ASM - Super Mario Engine (themed as Cario, a car), one .COM program for NASM
;   Group: Nisha Abbas 25F-0775, Fatima Ahmad 25F-0721   Instructor: Mr. Shahzad Tanveer
;   build:  nasm -f bin mario.asm -o MARIO.COM        run in DOSBox with  cycles=max
; Keys: Left/Right move, Left Shift run, Space jump, P pause, Esc back/exit, Enter select
; Debug keys (also in README): T = set clock to 5 s, C = set coins to 99
; Conventions: every procedure takes its inputs on the stack (first pushed = leftmost argument,
;   callee pops them with RET n) and preserves every register it does not return (PUSH/POP of AX CX DX BX SI DI).
;   Results come back in AX (and BX for GetTile); the procedure writes them into its saved slot.
; Fixed point 8.8: velocity is a word (high byte = whole pixels).  A position is a whole-pixel
;   word plus a fraction byte stored 8 bytes later in the same record (see AddFixed).
; Record layout (hero and every enemy/shell/mushroom):
;   +0 x  +2 y  +4 w  +6 h  (hit box, pixels)  +8 xfrac  +10 yfrac  +12 vx  +14 vy  +16 type  +18 timer
; Enemy types: 0 free, 1 Goomba(cone), 2 Koopa(tyre), 3 idle shell, 4 sliding shell, 5 mushroom(fuel can), 6 flat Goomba
        org 100h

; ---------------------------------------------------------------- constants
COL_BLACK       equ 0
COL_WHITE       equ 4
COL_PINK        equ 7
COL_GOLD        equ 11
COL_RED         equ 13
COL_TEAL        equ 15
COL_SKY         equ 21
S_TITLE         equ 0
S_PLAY          equ 1
S_PAUSE         equ 2
S_DYING         equ 3
S_LIFE          equ 4
S_WIN           equ 5
S_DONE          equ 6
S_OVER          equ 7
S_EXIT          equ 8
K_ESC           equ 01h
K_T             equ 14h
K_P             equ 19h
K_ENTER         equ 1Ch
K_C             equ 2Eh
K_SHIFT         equ 2Ah
K_SPACE         equ 39h
K_UP            equ 48h
K_LEFT          equ 4Bh
K_RIGHT         equ 4Dh
K_DOWN          equ 50h
ACCEL           equ 0040h    ; 2x manual (0020h)
FRICTION        equ 0020h    ; 2x manual (0010h)
WALK_MAX        equ 0300h    ; 2x manual (0180h)
RUN_MAX         equ 0500h    ; 2x manual (0280h)
GRAVITY         equ 0100h    ; 4x manual: gravity scales with the square of the speed factor
MAX_FALL        equ 0800h    ; 2x manual (0400h)
JUMP_V          equ 0F480h   ; -11.5 px/frame: jump still about 3.8 tiles with the stronger gravity
JUMP_CUT        equ 0FC00h   ; 2x manual (FE00h)
BOUNCE          equ 0FA00h   ; 2x manual (FD00h)
BOUNCE_HI       equ 0F800h   ; 2x manual (FC00h)
SHELL_V         equ 0600h    ; 2x manual (0300h)
SHELL_BACK      equ 0FA00h   ; -SHELL_V
DIE_HOP         equ 0F634h   ; death hop still about 48 px
INVULN_FRAMES   equ 60
SOLID_MASK      equ 00FEh               ; tile codes 1..7 are solid (one bit per code)
MAX_CAM         equ 3520                ; level width 3840 - 320
TIMER_DIV       equ 39772               ; 1193182 / 39772 = 30 ticks per second

; ---------------------------------------------------------------- start-up
; ----------------------------------------------------------------------
; Procedure: start
; Purpose:  Program entry. Sets VGA mode 13h, reserves the frame buffer segment (CS+1000h), decodes
;           sprites and level, loads the palette, hooks INT 08h (30 Hz) and INT 09h, runs the game
;           loop (wait for a tick, run the state procedure, Flip), and on exit restores the timer
;           rate, both vectors and text mode before returning to DOS.
; Inputs:   none
; Outputs:  none (ends with INT 21h AH=4Ch)
; Changes:  all registers (program entry point)
start:  cld
        mov ax,13h                      ; VGA mode 13h
        int 10h
        mov ax,cs                       ; frame buffer = the 64 KB segment after ours
        add ax,1000h
        mov [bufseg],ax
        call BuildXlat
        call DecodeSprites
        call DecodeLevel
        call LoadPalette
        mov ax,3508h                    ; save and replace the timer vector
        int 21h
        mov [old_int8],bx
        mov [old_int8+2],es
        mov dx,Int8Handler
        mov ax,2508h
        int 21h
        mov ax,3509h                    ; save and replace the keyboard vector
        int 21h
        mov [old_int9],bx
        mov [old_int9+2],es
        mov dx,Int9Handler
        mov ax,2509h
        int 21h
        push cs
        pop es
        mov al,36h                      ; timer channel 0 to 30 Hz
        out 43h,al
        mov ax,TIMER_DIV
        out 40h,al
        mov al,ah
        out 40h,al
mainloop:
        mov ax,[ticks]                  ; wait for the next timer tick
.wait:  cmp ax,[ticks]
        je .wait
        mov bx,[state]                  ; jump table indexed by the state number
        shl bx,1
        call word [state_table+bx]
        call Flip
        cmp word [state],S_EXIT
        jne mainloop
        mov al,36h                      ; the one exit path: timer rate back to 18.2 Hz
        out 43h,al
        xor al,al
        out 40h,al
        out 40h,al
        push ds
        lds dx,[old_int8]
        mov ax,2508h
        int 21h
        pop ds
        push ds
        lds dx,[old_int9]
        mov ax,2509h
        int 21h
        pop ds
        mov ax,3                        ; text mode
        int 10h
        mov ax,4C00h                    ; back to DOS
        int 21h

; ---------------------------------------------------------------- interrupt handlers
; ----------------------------------------------------------------------
; Procedure: Int8Handler
; Purpose:  Timer interrupt (INT 08h): count one tick for the game loop, then chain to the original
;           BIOS handler.
; Inputs:   none (hardware interrupt, 30 per second)
; Outputs:  [ticks] + 1
; Changes:  none (the original handler ends with IRET)
Int8Handler:
        inc word [cs:ticks]
        jmp far [cs:old_int8]

; ----------------------------------------------------------------------
; Procedure: Int9Handler
; Purpose:  Keyboard interrupt (INT 09h): read the scan code from port 60h and keep keytab[scan
;           code] = 1 while the key is held, 0 when released. The E0h prefix is ignored. Sends the
;           end-of-interrupt signal.
; Inputs:   scan code from port 60h
; Outputs:  keytab (128-byte key-state table)
; Changes:  none (AX and BX are saved; IRET restores the flags)
Int9Handler:
        push ax
        push bx
        in al,60h
        cmp al,0E0h
        je .eoi
        mov bl,al
        and bl,7Fh
        xor bh,bh
        mov ah,1
        test al,80h
        jz .store
        xor ah,ah
.store: mov [cs:keytab+bx],ah
.eoi:   mov al,20h
        out 20h,al
        pop bx
        pop ax
        iret

; ---------------------------------------------------------------- game states (jump table entries)
; ----------------------------------------------------------------------
; Procedure: s_title
; Purpose:  TITLE state: draws the live level start with the menu panel. Up/Down move the highlight,
;           Enter on START begins a new game, Enter on EXIT or Esc leaves the program.
; Inputs:   keytab (Up, Down, Enter, Esc), [menu]
; Outputs:  [menu], [state] (PLAY or EXIT), new game data
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_title:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        call ResetLevel
        call DrawScene
        push 40
        push 32
        push 240
        push 112
        push COL_GOLD
        call Panel
        push title_texts
        call DrawTexts
        mov ax,84
        cmp word [menu],0
        je .arrow
        mov ax,100
.arrow: push 104
        push ax
        push '>'
        push COL_GOLD
        call DrawChar
        cmp byte [keytab+K_UP],0
        je .down
        mov word [menu],0
.down:  cmp byte [keytab+K_DOWN],0
        je .esc
        mov word [menu],1
.esc:   cmp byte [keytab+K_ESC],0
        jne .quit
        cmp byte [keytab+K_ENTER],0
        je .done
        mov byte [keytab+K_ENTER],0
        cmp word [menu],0
        jne .quit
        call NewGame
        mov word [state],S_PLAY
        jmp .done
.quit:  mov word [state],S_EXIT
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_play
; Purpose:  PLAYING state: one frame in the order of manual section 5.13: P and Esc, debug keys,
;           UpdateHero, UpdateEnts, ResolveHero, TouchTiles, Clock, pit check, Camera, DrawWorld. It
;           stops early when Mario dies or touches the flag.
; Inputs:   keytab and all game data
; Outputs:  [state] may change (PAUSE, TITLE, DYING, WIN)
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_play:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp byte [keytab+K_P],0
        je .esc
        mov byte [keytab+K_P],0
        mov word [state],S_PAUSE
        jmp .done
.esc:   cmp byte [keytab+K_ESC],0
        je .frame
        mov byte [keytab+K_ESC],0
        mov word [state],S_TITLE
        jmp .done
.frame: cmp byte [keytab+K_T],0         ; debug keys
        je .debug_c
        mov word [time],5
.debug_c:
        cmp byte [keytab+K_C],0
        je .step
        mov word [coins],99
.step:  mov ax,[hero_y]
        add ax,[hero_h]
        mov [prevfeet],ax               ; feet position before this frame's move
        call UpdateHero
        call UpdateEnts
        call ResolveHero
        cmp word [state],S_PLAY         ; hurt to death this frame: skip the rest of the logic
        jne .camera
        call TouchTiles
        cmp word [state],S_PLAY         ; flag touched: the clock is frozen from now on
        jne .camera
        call Clock
        cmp word [hero_y],192           ; pit
        jl .camera
        push 1
        call Die
.camera: call Camera
        call DrawWorld
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_pause
; Purpose:  PAUSED state: draws the frozen world and the PAUSED panel. P resumes (the clock restarts
;           from now), Esc returns to the title.
; Inputs:   keytab (P, Esc)
; Outputs:  [state] (PLAY or TITLE), [lastsec]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_pause:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        call DrawWorld
        push 80
        push 76
        push 160
        push 48
        push COL_GOLD
        call Panel
        push pause_texts
        call DrawTexts
        cmp byte [keytab+K_P],0
        je .esc
        mov byte [keytab+K_P],0
        mov ax,[ticks]                  ; the clock restarts from now
        mov [lastsec],ax
        mov word [state],S_PLAY
.esc:   cmp byte [keytab+K_ESC],0
        je .done
        mov byte [keytab+K_ESC],0
        mov word [state],S_TITLE
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_dying
; Purpose:  DYING state: Mario hops (not for pits) and falls off the screen with gravity and no
;           collisions. After 45 frames lives-1, then LIFE LOST or GAME OVER.
; Inputs:   [dtm], [lives], hero data
; Outputs:  [state] (LIFE or OVER), [lives], [dtm]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_dying:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        add word [hero_vy],GRAVITY
        push hero_y
        push word [hero_vy]
        call AddFixed
        call DrawWorld
        dec word [dtm]
        jnz .done
        dec word [lives]
        mov word [dtm],60
        mov word [state],S_LIFE
        cmp word [lives],0
        jne .done
        mov word [state],S_OVER
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_life
; Purpose:  LIFE LOST state: black screen with WORLD 1-1, the car icon and the lives left for 60
;           frames (2 s), then ResetLevel and PLAYING.
; Inputs:   [dtm], [lives]
; Outputs:  [state] (PLAY), level reset when the time is over
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_life:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push COL_BLACK
        call ClearBuf
        push 48
        push 32
        push 224
        push 136
        push COL_TEAL
        call Panel
        push life_texts
        call DrawTexts
        push 112
        push 88
        push spr_car_stand
        push 0
        call DrawSprite
        push 152
        push 96
        push word [lives]
        push 0
        push 2
        call DrawNum
        dec word [dtm]
        jnz .done
        call ResetLevel
        mov word [state],S_PLAY
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_win
; Purpose:  WIN SEQUENCE state: Mario slides down the pole, disappears for about 1 s, then the time
;           bonus (time x 50) is added to the score and LEVEL COMPLETE starts.
; Inputs:   hero data, [time], [dtm]
; Outputs:  [state] (DONE), [bonus], [score]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_win:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[hero_y]
        add ax,[hero_h]
        cmp ax,144
        jge .walk
        add word [hero_y],4
        jmp .draw
.walk:  cmp word [dtm],0
        jne .count
        mov word [dtm],30
        mov word [hero_y],300           ; Mario "disappears" into the castle
.count: dec word [dtm]
        jnz .draw
        mov ax,[time]
        mov cx,50
        mul cx
        mov [bonus],ax
        push ax
        call AddScore
        mov word [state],S_DONE
.draw:  call DrawWorld
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: s_end
; Purpose:  LEVEL COMPLETE and GAME OVER state (same layout): final score, coins, time and the time
;           bonus. Enter returns to the title.
; Inputs:   [state] (DONE or OVER), score data, keytab (Enter)
; Outputs:  [state] (TITLE)
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
s_end:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push COL_BLACK
        call ClearBuf
        mov si,str_over
        mov bx,COL_RED
        cmp word [state],S_DONE
        jne .draw
        mov si,str_done
        mov bx,COL_GOLD
.draw:  push 24
        push 16
        push 272
        push 160
        push bx
        call Panel
        push 96
        push 36
        push si
        push bx
        call DrawText
        push end_texts
        call DrawTexts
        push 176
        push 76
        push word [score]
        push word [score+2]
        push 6
        call DrawNum
        push 176
        push 96
        push word [coins]
        push 0
        push 2
        call DrawNum
        push 176
        push 116
        push word [time]
        push 0
        push 3
        call DrawNum
        cmp word [bonus],0
        je .enter
        push 64
        push 136
        push str_bonus
        push COL_WHITE
        call DrawText
        push 176
        push 136
        push word [bonus]
        push 0
        push 5
        call DrawNum
.enter: cmp byte [keytab+K_ENTER],0
        je .done
        mov byte [keytab+K_ENTER],0
        mov word [state],S_TITLE
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- game setup
; ----------------------------------------------------------------------
; Procedure: NewGame
; Purpose:  Start a new game: score 0, coins 0, lives 3, then a fresh level.
; Inputs:   none
; Outputs:  none
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
NewGame:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        xor ax,ax
        mov [score],ax
        mov [score+2],ax
        mov [coins],ax
        mov word [lives],3
        call ResetLevel
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: ResetLevel
; Purpose:  Original map -> working map (REP MOVSW), enemy start table, hero start values, clock and
;           camera. Used for every new life and every new game.
; Inputs:   none
; Outputs:  working map, enemy table, hero data, [cam], [bonus], [lastsec]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
ResetLevel:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push es
        push ds
        pop es
        cld
        mov si,lvl
        mov di,map
        mov cx,1440
        rep movsw
        mov si,enemy_start
        mov di,ents
        mov cx,80
        rep movsw
        mov si,hero_tpl
        mov di,hero_x
        mov cx,14
        rep movsw
        mov ax,[ticks]
        mov [lastsec],ax
        mov word [cam],0
        mov word [bonus],0
        pop es
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- tiles
; ----------------------------------------------------------------------
; Procedure: GetTile
; Purpose:  Tile code at a world PIXEL position. Outside the map: left/right = solid wall,
;           above/below = sky.
; Inputs:   px, py (pushed in this order, world pixels)
; Outputs:  AX = tile code, BX = address of that tile in the working map
; Changes:  AX and BX (results); the others are saved with PUSH/POP
GetTile:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[bp+6]
        mov bx,[bp+4]
        mov si,dummy_wall
        cmp ax,3840
        jae .read
        mov si,dummy_sky
        cmp bx,192
        jae .read
        mov cl,4                        ; pixel -> tile
        shr ax,cl
        shr bx,cl
        mov dx,bx
        mov cl,8                        ; row * 240 = row*256 - row*16
        shl bx,cl
        mov cl,4
        shl dx,cl
        sub bx,dx
        add bx,ax
        add bx,map
        mov si,bx
.read:  mov al,[si]
        xor ah,ah
        mov [bp-2],ax
        mov [bp-8],si
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: Scan
; Purpose:  Look at the tiles along a line of len pixels starting at (x,y), going down when
;           vertical<>0 and right otherwise, with probes at most 15 pixels apart.
; Inputs:   x, y, len, vertical (pushed in this order)
; Outputs:  AX = bit mask, bit n set when tile code n was seen
; Changes:  AX (result); the others are saved with PUSH/POP
Scan:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        xor di,di
        mov si,[bp+6]
        dec si                          ; offset of the last pixel
.probe: mov ax,[bp+10]
        mov bx,[bp+8]
        cmp word [bp+4],0
        je .across
        add bx,si
        jmp .look
.across: add ax,si
.look:  push ax
        push bx
        call GetTile
        mov cx,ax
        mov ax,1
        shl ax,cl
        or di,ax
        test si,si
        jz .end
        sub si,15                       ; probes at most 15 pixels apart: no tile row is missed
        jns .probe
        xor si,si
        jmp .probe
.end:   mov [bp-2],di
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 8

; ----------------------------------------------------------------------
; Procedure: Hit
; Purpose:  Mario's head hit the block at this pixel: brick (Super Mario breaks it, +50), coin block
;           (becomes empty, +200 and coins+1) or mushroom block (becomes empty and a mushroom
;           appears on top).
; Inputs:   px, py (pushed in this order)
; Outputs:  working map changed; score, coins or enemy table changed
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Hit:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        push word [bp+6]
        push word [bp+4]
        call GetTile
        cmp ax,2
        je .brick
        cmp ax,3
        je .coin_block
        cmp ax,4
        jne .done
        mov byte [bx],5                 ; mushroom block becomes empty
        mov si,ents
        mov cx,8
.find:  cmp word [si+16],0
        je .spawn
        add si,20
        dec cx
        jnz .find
        jmp .done
.spawn: mov di,si
        mov si,mush_tpl
        push es
        push ds
        pop es
        cld
        mov cx,10
        rep movsw
        pop es
        sub di,20
        mov ax,[bp+6]
        and ax,0FFF0h
        mov [di],ax
        mov ax,[bp+4]
        and ax,0FFF0h
        sub ax,16
        mov [di+2],ax
        jmp .done
.brick: cmp word [hero_hp],2            ; only Super Mario breaks bricks
        jne .done
        mov byte [bx],0
        push 50
        call AddScore
        jmp .done
.coin_block:
        mov byte [bx],5
        call AddCoin
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: TouchPoint
; Purpose:  One pixel position of Mario: a coin tile is collected, a flag pole tile starts the win
;           sequence and scores by the map row of Mario's feet.
; Inputs:   px, py (pushed in this order)
; Outputs:  map, score, coins, [state] (WIN)
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
TouchPoint:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp word [state],S_PLAY
        jne .done
        push word [bp+6]
        push word [bp+4]
        call GetTile
        cmp ax,8
        jne .pole
        mov byte [bx],0
        call AddCoin
        jmp .done
.pole:  cmp ax,9
        jne .done
        mov ax,[hero_y]                 ; points by the map row of Mario's feet
        add ax,[hero_h]
        dec ax
        mov cl,4
        shr ax,cl
        cmp ax,9
        jbe .row
        mov ax,9
.row:   shl ax,1
        mov bx,ax
        push word [flag_points+bx]
        call AddScore
        mov ax,[bp+6]                   ; snap to the pole
        and ax,0FFF0h
        add ax,2
        mov [hero_x],ax
        mov word [hero_vx],0
        mov word [hero_vy],0
        mov word [on_ground],1
        mov word [dtm],0
        mov word [state],S_WIN
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 4

; ----------------------------------------------------------------------
; Procedure: TouchColumn
; Purpose:  Look at Mario's head, middle and feet along one pixel column with TouchPoint.
; Inputs:   px (one word on the stack)
; Outputs:  map, score, coins, [state]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
TouchColumn:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov bx,[bp+4]                   ; BX = pixel column to look at
        push bx                         ; head
        push word [hero_y]
        call TouchPoint
        mov ax,[hero_h]                 ; middle
        shr ax,1
        add ax,[hero_y]
        push bx
        push ax
        call TouchPoint
        mov ax,[hero_y]                 ; feet (last pixel row of the hit box)
        add ax,[hero_h]
        dec ax
        push bx
        push ax
        call TouchPoint
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: TouchTiles
; Purpose:  Coins and flag pole against the whole hit box: left edge, centre and right edge columns.
; Inputs:   none
; Outputs:  map, score, coins, [state]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
TouchTiles:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov bx,[hero_x]                 ; left edge of the hit box
        push bx
        call TouchColumn
        mov bx,[hero_x]                 ; centre
        add bx,6
        push bx
        call TouchColumn
        mov bx,[hero_x]                 ; right edge = x + width - 1
        add bx,[hero_w]
        dec bx
        push bx
        call TouchColumn
        pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ---------------------------------------------------------------- score and lives
; ----------------------------------------------------------------------
; Procedure: AddScore
; Purpose:  Add points to the 32-bit score with ADD/ADC and clamp it at 999,999.
; Inputs:   points (one word on the stack)
; Outputs:  [score], [score+2]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
AddScore:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        mov ax,[bp+4]
        add [score],ax
        adc word [score+2],0
        cmp word [score+2],0Fh
        jb .done
        ja .clamp
        cmp word [score],423Fh
        jbe .done
.clamp: mov word [score+2],0Fh
        mov word [score],423Fh
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

; ----------------------------------------------------------------------
; Procedure: AddLife
; Purpose:  One more life, never above 99.
; Inputs:   none
; Outputs:  [lives]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
AddLife:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp word [lives],99
        jae .done
        inc word [lives]
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: AddCoin
; Purpose:  Coins + 1 and +200 points. At 100 coins the counter returns to 0 and a life is added.
; Inputs:   none
; Outputs:  [coins], [score], [lives]
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
AddCoin:
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        inc word [coins]
        push 200
        call AddScore
        cmp word [coins],100
        jb .done
        mov word [coins],0
        call AddLife
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        ret

; ----------------------------------------------------------------------
; Procedure: Die
; Purpose:  Start the death sequence: state DYING for 45 frames; Mario hops up first unless pit<>0.
;           Ignored when the state is not PLAYING.
; Inputs:   pit (one word: 0 = normal death, 1 = pit)
; Outputs:  [state], [dtm], hero speeds
; Changes:  none (AX, CX, DX, BX, SI, DI are saved with PUSH and restored with POP)
Die:
        push bp
        mov bp,sp
        push ax
        push cx
        push dx
        push bx
        push si
        push di
        cmp word [state],S_PLAY
        jne .done
        mov word [state],S_DYING
        mov word [dtm],45
        mov word [on_ground],0
        mov word [hero_vx],0
        mov word [hero_vy],0
        cmp word [bp+4],0
        jne .done
        mov word [hero_vy],DIE_HOP
.done:  pop di
        pop si
        pop bx
        pop dx
        pop cx
        pop ax
        pop bp
        ret 2

