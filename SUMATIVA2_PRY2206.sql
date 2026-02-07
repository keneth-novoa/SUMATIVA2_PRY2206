SET SERVEROUTPUT ON;

/* ============================================================
   0) PARAMETRO BIND DEL PERIODO (anio a procesar)
   - Si quieres cambiar el anio, cambia el valor de :p_periodo
   ============================================================ */
VARIABLE p_periodo NUMBER;

BEGIN
  /* Regla usada:
     - En enero se informa anio anterior
     - En otros meses, anio actual
  */
  IF EXTRACT(MONTH FROM SYSDATE) = 1 THEN
    :p_periodo := EXTRACT(YEAR FROM SYSDATE) - 1;
  ELSE
    :p_periodo := EXTRACT(YEAR FROM SYSDATE);
  END IF;
END;
/
PRINT p_periodo;

/* ============================================================
   1) BLOQUE PL/SQL ANONIMO 
   ============================================================ */
DECLARE
  /* ============================================================
     PARAMETRO DE EJECUCION 
     ============================================================ */
  v_anno_proceso NUMBER := :p_periodo;

  /* ============================================================
     VARRAY DE TIPOS DE TRANSACCION 
     1=Avance, 2=Super Avance
     ============================================================ */
  TYPE t_tipos_tx IS VARRAY(2) OF NUMBER;
  v_tipos_tx t_tipos_tx := t_tipos_tx(102, 103);

  /* ============================================================
     VARIABLES DE CALCULO 
     ============================================================ */
  v_monto_base   NUMBER;
  v_tasa         NUMBER;
  v_monto_total  NUMBER;
  v_porc_aporte  NUMBER;
  v_aporte       NUMBER;

  /* ============================================================
     CONTADORES DE CONTROL
     - v_total_fuente: total esperado a procesar
     - v_det_iterados: total efectivamente iterado en detalle
     - v_det_insertados / v_res_insertados: filas insertadas
     - v_errores: errores controlados
     ============================================================ */
  v_total_fuente   NUMBER := 0;
  v_det_iterados   NUMBER := 0;
  v_det_insertados NUMBER := 0;
  v_res_insertados NUMBER := 0;
  v_errores        NUMBER := 0;

  /* ============================================================
     EXCEPCIONES
     - Predefinida: NO_DATA_FOUND
     - No predefinida: ORA-00942 (tabla no existe)
     - Definida usuario: e_periodo_invalido
     ============================================================ */
  e_tabla_no_existe EXCEPTION;
  PRAGMA EXCEPTION_INIT(e_tabla_no_existe, -942);

  e_periodo_invalido EXCEPTION;

  /* ============================================================
     RECORD PL/SQL 
     ============================================================ */
  TYPE r_detalle_type IS RECORD (
    numrun            cliente.numrun%TYPE,
    dvrun             cliente.dvrun%TYPE,
    nro_tarjeta       tarjeta_cliente.nro_tarjeta%TYPE,
    nro_transaccion   transaccion_tarjeta_cliente.nro_transaccion%TYPE,
    fecha_transaccion transaccion_tarjeta_cliente.fecha_transaccion%TYPE,
    tipo_transaccion  tipo_transaccion_tarjeta.nombre_tptran_tarjeta%TYPE,
    monto_base        transaccion_tarjeta_cliente.monto_transaccion%TYPE,
    tasa              tipo_transaccion_tarjeta.tasaint_tptran_tarjeta%TYPE
  );
  v_reg_det r_detalle_type;

  /* ============================================================
     CURSOR EXPLICITO SIN PARAMETRO 
     ============================================================ */
  CURSOR c_detalle IS
    SELECT
      c.numrun,
      c.dvrun,
      tt.nro_tarjeta,
      tt.nro_transaccion,
      tt.fecha_transaccion,
      ttt.nombre_tptran_tarjeta AS tipo_transaccion,
      tt.monto_transaccion      AS monto_base,
      ttt.tasaint_tptran_tarjeta AS tasa
    FROM transaccion_tarjeta_cliente tt
      JOIN tarjeta_cliente tc
        ON tc.nro_tarjeta = tt.nro_tarjeta
      JOIN cliente c
        ON c.numrun = tc.numrun
      JOIN tipo_transaccion_tarjeta ttt
        ON ttt.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
    WHERE tt.cod_tptran_tarjeta IN (v_tipos_tx(1), v_tipos_tx(2))
      AND EXTRACT(YEAR FROM tt.fecha_transaccion) = v_anno_proceso
    ORDER BY tt.fecha_transaccion ASC, c.numrun ASC;

  /* ============================================================
     CURSOR EXPLICITO CON PARAMETRO 
     ============================================================ */
  CURSOR c_resumen(p_mes NUMBER, p_cod_tipo NUMBER) IS
    SELECT
      tt.monto_transaccion       AS monto_base,
      ttt.tasaint_tptran_tarjeta AS tasa
    FROM transaccion_tarjeta_cliente tt
      JOIN tipo_transaccion_tarjeta ttt
        ON ttt.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
    WHERE tt.cod_tptran_tarjeta = p_cod_tipo
      AND EXTRACT(YEAR FROM tt.fecha_transaccion)  = v_anno_proceso
      AND EXTRACT(MONTH FROM tt.fecha_transaccion) = p_mes;

BEGIN
  DBMS_OUTPUT.PUT_LINE('==============================================');
  DBMS_OUTPUT.PUT_LINE('INICIO PROCESO SBIF');
  DBMS_OUTPUT.PUT_LINE('Anio a procesar: ' || v_anno_proceso);
  DBMS_OUTPUT.PUT_LINE('==============================================');

  /* ============================================================
     Validacion de periodo 
     ============================================================ */
  IF v_anno_proceso < 2000 OR v_anno_proceso > 2999 THEN
    RAISE e_periodo_invalido;
  END IF;

  /* ============================================================
     Total esperado a procesar 
     ============================================================ */
  SELECT COUNT(*)
    INTO v_total_fuente
  FROM transaccion_tarjeta_cliente tt
  WHERE tt.cod_tptran_tarjeta IN (v_tipos_tx(1), v_tipos_tx(2))
    AND EXTRACT(YEAR FROM tt.fecha_transaccion) = v_anno_proceso;

  DBMS_OUTPUT.PUT_LINE('Total registros fuente a procesar: ' || v_total_fuente);

  /* ============================================================
     TRUNCATE tablas destino 
     ============================================================ */
  BEGIN
    EXECUTE IMMEDIATE 'TRUNCATE TABLE detalle_aporte_sbif';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE resumen_aporte_sbif';
  EXCEPTION
    WHEN e_tabla_no_existe THEN
      DBMS_OUTPUT.PUT_LINE('Error ORA-00942: No existe DETALLE_APORTE_SBIF o RESUMEN_APORTE_SBIF.');
      RAISE;
  END;

  /* ============================================================
     2) CARGA DETALLE_APORTE_SBIF
     ============================================================ */
  FOR r IN c_detalle LOOP
    BEGIN
      v_det_iterados := v_det_iterados + 1;

      /* Cargar RECORD (requisito l) */
      v_reg_det.numrun            := r.numrun;
      v_reg_det.dvrun             := r.dvrun;
      v_reg_det.nro_tarjeta       := r.nro_tarjeta;
      v_reg_det.nro_transaccion   := r.nro_transaccion;
      v_reg_det.fecha_transaccion := r.fecha_transaccion;
      v_reg_det.tipo_transaccion  := r.tipo_transaccion;
      v_reg_det.monto_base        := r.monto_base;
      v_reg_det.tasa              := r.tasa;

      /* Calculos en PL/SQL */
      v_monto_base  := ROUND(v_reg_det.monto_base);
      v_tasa        := NVL(v_reg_det.tasa, 0);
      v_monto_total := ROUND(v_monto_base * (1 + v_tasa));

      BEGIN
        SELECT porc_aporte_sbif
          INTO v_porc_aporte
        FROM tramo_aporte_sbif
        WHERE v_monto_total BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;
      EXCEPTION
        WHEN NO_DATA_FOUND THEN
          /* Excepcion predefinida documentada */
          v_porc_aporte := 0;
      END;

      v_aporte := ROUND(v_monto_total * (v_porc_aporte / 100));

      INSERT INTO detalle_aporte_sbif
        (numrun, dvrun, nro_tarjeta, nro_transaccion, fecha_transaccion,
         tipo_transaccion, monto_transaccion, aporte_sbif)
      VALUES
        (v_reg_det.numrun, v_reg_det.dvrun, v_reg_det.nro_tarjeta, v_reg_det.nro_transaccion,
         v_reg_det.fecha_transaccion, v_reg_det.tipo_transaccion, v_monto_total, v_aporte);

      v_det_insertados := v_det_insertados + 1;

    EXCEPTION
      WHEN DUP_VAL_ON_INDEX THEN
        v_errores := v_errores + 1;
        DBMS_OUTPUT.PUT_LINE(
          'DUP_VAL_ON_INDEX en DETALLE (run='||r.numrun||
          ', tarjeta='||r.nro_tarjeta||', trans='||r.nro_transaccion||')'
        );
      WHEN VALUE_ERROR THEN
        v_errores := v_errores + 1;
        DBMS_OUTPUT.PUT_LINE(
          'VALUE_ERROR en DETALLE (run='||r.numrun||
          ', tarjeta='||r.nro_tarjeta||', trans='||r.nro_transaccion||')'
        );
      WHEN OTHERS THEN
        v_errores := v_errores + 1;
        DBMS_OUTPUT.PUT_LINE(
          'Error DETALLE (run='||r.numrun||
          ', tarjeta='||r.nro_tarjeta||
          ', trans='||r.nro_transaccion||
          '): '||SQLCODE||' - '||SQLERRM
        );
    END;
  END LOOP;

  /* ============================================================
     3) CARGA RESUMEN_APORTE_SBIF (mes 1..12, luego tipo)
     ============================================================ */
  FOR v_mes IN 1..12 LOOP

    /* ---------- 3.A AVANCE ---------- */
    DECLARE
      v_total_monto  NUMBER := 0;
      v_total_aporte NUMBER := 0;
      v_count        NUMBER := 0;
      v_tipo_nombre  VARCHAR2(50);
    BEGIN
      SELECT nombre_tptran_tarjeta
        INTO v_tipo_nombre
      FROM tipo_transaccion_tarjeta
      WHERE cod_tptran_tarjeta = v_tipos_tx(1);

      FOR x IN c_resumen(v_mes, v_tipos_tx(1)) LOOP
        BEGIN
          v_monto_base  := ROUND(x.monto_base);
          v_tasa        := NVL(x.tasa, 0);
          v_monto_total := ROUND(v_monto_base * (1 + v_tasa));

          BEGIN
            SELECT porc_aporte_sbif
              INTO v_porc_aporte
            FROM tramo_aporte_sbif
            WHERE v_monto_total BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;
          EXCEPTION
            WHEN NO_DATA_FOUND THEN
              v_porc_aporte := 0;
          END;

          v_aporte := ROUND(v_monto_total * (v_porc_aporte / 100));

          v_total_monto  := v_total_monto  + v_monto_total;
          v_total_aporte := v_total_aporte + v_aporte;
          v_count := v_count + 1;

        EXCEPTION
          WHEN VALUE_ERROR THEN
            v_errores := v_errores + 1;
            DBMS_OUTPUT.PUT_LINE('VALUE_ERROR en RESUMEN AVANCE (mes='||v_mes||')');
          WHEN OTHERS THEN
            v_errores := v_errores + 1;
            DBMS_OUTPUT.PUT_LINE('Error RESUMEN AVANCE (mes='||v_mes||'): '||SQLCODE||' - '||SQLERRM);
        END;
      END LOOP;

      IF v_count > 0 THEN
        INSERT INTO resumen_aporte_sbif
          (mes_anno, tipo_transaccion, monto_total_transacciones, aporte_total_abif)
        VALUES
          (LPAD(v_mes,2,'0') || TO_CHAR(v_anno_proceso),
           v_tipo_nombre,
           ROUND(v_total_monto),
           ROUND(v_total_aporte));

        v_res_insertados := v_res_insertados + 1;
      END IF;
    END;

    /* ---------- 3.B SUPER AVANCE ---------- */
    DECLARE
      v_total_monto  NUMBER := 0;
      v_total_aporte NUMBER := 0;
      v_count        NUMBER := 0;
      v_tipo_nombre  VARCHAR2(50);
    BEGIN
      SELECT nombre_tptran_tarjeta
        INTO v_tipo_nombre
      FROM tipo_transaccion_tarjeta
      WHERE cod_tptran_tarjeta = v_tipos_tx(2);

      FOR x IN c_resumen(v_mes, v_tipos_tx(2)) LOOP
        BEGIN
          v_monto_base  := ROUND(x.monto_base);
          v_tasa        := NVL(x.tasa, 0);
          v_monto_total := ROUND(v_monto_base * (1 + v_tasa));

          BEGIN
            SELECT porc_aporte_sbif
              INTO v_porc_aporte
            FROM tramo_aporte_sbif
            WHERE v_monto_total BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;
          EXCEPTION
            WHEN NO_DATA_FOUND THEN
              v_porc_aporte := 0;
          END;

          v_aporte := ROUND(v_monto_total * (v_porc_aporte / 100));

          v_total_monto  := v_total_monto  + v_monto_total;
          v_total_aporte := v_total_aporte + v_aporte;
          v_count := v_count + 1;

        EXCEPTION
          WHEN VALUE_ERROR THEN
            v_errores := v_errores + 1;
            DBMS_OUTPUT.PUT_LINE('VALUE_ERROR en RESUMEN SUPER (mes='||v_mes||')');
          WHEN OTHERS THEN
            v_errores := v_errores + 1;
            DBMS_OUTPUT.PUT_LINE('Error RESUMEN SUPER (mes='||v_mes||'): '||SQLCODE||' - '||SQLERRM);
        END;
      END LOOP;

      IF v_count > 0 THEN
        INSERT INTO resumen_aporte_sbif
          (mes_anno, tipo_transaccion, monto_total_transacciones, aporte_total_abif)
        VALUES
          (LPAD(v_mes,2,'0') || TO_CHAR(v_anno_proceso),
           v_tipo_nombre,
           ROUND(v_total_monto),
           ROUND(v_total_aporte));

        v_res_insertados := v_res_insertados + 1;
      END IF;
    END;

  END LOOP;

  /* ============================================================
     4) CONFIRMACION 
     - Commit solo si se itero todo lo esperado
     ============================================================ */
  IF v_det_iterados = v_total_fuente THEN
    COMMIT;
    DBMS_OUTPUT.PUT_LINE('COMMIT aplicado: iterados='||v_det_iterados||' / total='||v_total_fuente);
  ELSE
    ROLLBACK;
    RAISE_APPLICATION_ERROR(
      -20001,
      'No se completaron todas las iteraciones. Iterados='||v_det_iterados||' Total='||v_total_fuente
    );
  END IF;

  DBMS_OUTPUT.PUT_LINE('==============================================');
  DBMS_OUTPUT.PUT_LINE('PROCESO FINALIZADO');
  DBMS_OUTPUT.PUT_LINE('Anio procesado           : ' || v_anno_proceso);
  DBMS_OUTPUT.PUT_LINE('Detalle iterados         : ' || v_det_iterados);
  DBMS_OUTPUT.PUT_LINE('Detalle insertados       : ' || v_det_insertados);
  DBMS_OUTPUT.PUT_LINE('Resumen filas insertadas : ' || v_res_insertados);
  DBMS_OUTPUT.PUT_LINE('Errores controlados      : ' || v_errores);
  DBMS_OUTPUT.PUT_LINE('==============================================');

EXCEPTION
  WHEN e_periodo_invalido THEN
    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('Periodo invalido en :p_periodo -> ' || :p_periodo);

  WHEN OTHERS THEN
    ROLLBACK;
    DBMS_OUTPUT.PUT_LINE('FALLO GENERAL: ' || SQLCODE || ' - ' || SQLERRM);
END;
/

  /* ============================================================
     6) visual
     ============================================================ */ 
      
SELECT COUNT(*) AS total_detalle FROM detalle_aporte_sbif;
SELECT COUNT(*) AS total_resumen FROM resumen_aporte_sbif;
/*============================================================ */
SELECT *
FROM detalle_aporte_sbif
ORDER BY fecha_transaccion, numrun;
/*============================================================ */
SELECT *
FROM resumen_aporte_sbif
ORDER BY mes_anno, tipo_transaccion;
/*============================================================ */
SELECT mes_anno, tipo_transaccion, monto_total_transacciones, aporte_total_abif
FROM resumen_aporte_sbif
ORDER BY mes_anno, tipo_transaccion;
/*============================================================ */
SELECT numrun, dvrun, nro_tarjeta, nro_transaccion, fecha_transaccion, tipo_transaccion, monto_transaccion, aporte_sbif
FROM detalle_aporte_sbif
ORDER BY fecha_transaccion, numrun;
