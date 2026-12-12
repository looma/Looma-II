<!-- in production, the below should all be MINIMIZED versions -->
    <script src="js/jquery3.6.0.min.js">      </script>

    <?php require_once __DIR__ . '/looma-ch_id.php'; ?>
    <script>var LOOMA_CH_ID_PATTERN = <?php echo json_encode(CH_ID_PATTERN); ?>;</script>  <!-- used by looma-utilities.js -->
    <script src="js/looma-utilities.js"> </script>     <!-- Looma utility functions -->
<!--<script src="js/looma-utilities.min.js"> </script>   -->    <!-- Looma utility functions -->

    <script src="js/looma.js">           </script>      <!-- Looma common page functions -->
    <script src="js/looma-screenfull.js"></script>      <!-- implements FULLSCREEN mode  -->
    <script src="js/looma-keyboard.js">  </script>      <!-- adds a KEYBOARD button if the page has any inputs -->